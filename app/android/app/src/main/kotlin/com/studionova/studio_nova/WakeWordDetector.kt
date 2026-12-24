package com.studionova.studio_nova

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import java.nio.FloatBuffer
import kotlin.math.min

/**
 * Local openWakeWord ONNX pipeline (melspectrogram -> speech embedding -> nova.onnx).
 * Processes 16kHz PCM16 chunks in 1280-sample (80ms) steps completely offline.
 */
class WakeWordDetector(private val context: Context) {
    private val env: OrtEnvironment = OrtEnvironment.getEnvironment()
    private val melSession: OrtSession
    private val embedSession: OrtSession
    private val novaSession: OrtSession

    private val rawMaxLen = 16000 * 10
    private val rawBuffer = FloatArray(rawMaxLen)
    private var rawCount = 0

    // Melspectrogram ring buffer: keeps up to 150 frames of 32 bins
    private val melMaxFrames = 150
    private val melBins = 32
    private val melBuffer = ArrayList<FloatArray>(melMaxFrames + 16)

    // Embedding ring buffer: keeps up to 32 frames of 96 dims (needs 16 frames for nova.onnx)
    private val featMaxFrames = 32
    private val featDim = 96
    private val featBuffer = ArrayList<FloatArray>(featMaxFrames + 8)

    private var remainder = ShortArray(0)
    private var cooldownChunks = 0

    init {
        val melBytes = loadAssetBytes("flutter_assets/assets/wakeword/melspectrogram.onnx")
        val embedBytes = loadAssetBytes("flutter_assets/assets/wakeword/embedding_model.onnx")
        val novaBytes = loadAssetBytes("flutter_assets/assets/wakeword/nova.onnx")

        val opts = OrtSession.SessionOptions()
        opts.setIntraOpNumThreads(2)
        melSession = env.createSession(melBytes, opts)
        embedSession = env.createSession(embedBytes, opts)
        novaSession = env.createSession(novaBytes, opts)
        reset()
    }

    private fun loadAssetBytes(assetPath: String): ByteArray {
        return context.assets.open(assetPath).use { it.readBytes() }
    }

    @Synchronized
    fun reset() {
        rawCount = 0
        rawBuffer.fill(0f)
        melBuffer.clear()
        featBuffer.clear()
        remainder = ShortArray(0)
        cooldownChunks = 0
        // Prime mel & feature buffers with neutral frames just like openWakeWord init
        repeat(76) { melBuffer.add(FloatArray(melBins) { 0f }) }
        repeat(16) { featBuffer.add(FloatArray(featDim) { 0f }) }
    }

    /**
     * Feed arbitrary-length 16kHz mono PCM16 audio and return max wake-word score in [0..1].
     * Returns 0.0 during post-trigger cooldown to avoid double triggers.
     */
    @Synchronized
    fun processChunk(pcm16: ShortArray, threshold: Float): Pair<Float, Boolean> {
        val combined: ShortArray
        if (remainder.isNotEmpty()) {
            combined = ShortArray(remainder.size + pcm16.size)
            System.arraycopy(remainder, 0, combined, 0, remainder.size)
            System.arraycopy(pcm16, 0, combined, remainder.size, pcm16.size)
        } else {
            combined = pcm16
        }

        val step = 1280
        val usable = (combined.size / step) * step
        remainder = if (usable < combined.size) {
            combined.copyOfRange(usable, combined.size)
        } else {
            ShortArray(0)
        }

        var maxScore = 0f
        var triggered = false
        var offset = 0
        while (offset + step <= usable) {
            if (cooldownChunks > 0) {
                cooldownChunks--
            }
            appendRaw(combined, offset, step)
            val score = stepPipeline(step)
            if (score > maxScore) maxScore = score
            if (cooldownChunks == 0 && score >= threshold) {
                triggered = true
                cooldownChunks = 15 // ~1.2s cooldown
            }
            offset += step
        }
        return Pair(maxScore, triggered)
    }

    private fun appendRaw(src: ShortArray, offset: Int, len: Int) {
        if (rawCount + len <= rawMaxLen) {
            for (i in 0 until len) {
                rawBuffer[rawCount + i] = src[offset + i].toFloat()
            }
            rawCount += len
        } else {
            val shift = rawCount + len - rawMaxLen
            System.arraycopy(rawBuffer, shift, rawBuffer, 0, rawMaxLen - shift)
            rawCount = rawMaxLen - shift
            for (i in 0 until len) {
                rawBuffer[rawCount + i] = src[offset + i].toFloat()
            }
            rawCount += len
        }
    }

    private fun stepPipeline(nSamples: Int): Float {
        // Match AudioFeatures._streaming_melspectrogram: last nSamples + 480 samples (raw PCM float values)
        val contextWindow = min(rawCount, nSamples + 480)
        if (contextWindow < 400) return 0f
        val melInput = FloatArray(contextWindow)
        System.arraycopy(rawBuffer, rawCount - contextWindow, melInput, 0, contextWindow)

        val melInputName = melSession.inputNames.first()
        val melTensor = OnnxTensor.createTensor(
            env,
            FloatBuffer.wrap(melInput),
            longArrayOf(1L, contextWindow.toLong())
        )
        melTensor.use { t ->
            melSession.run(mapOf(melInputName to t)).use { result ->
                val rawOut = flattenFloats(result[0].value)
                val numFrames = rawOut.size / melBins
                for (f in 0 until numFrames) {
                    val frame = FloatArray(melBins)
                    val base = f * melBins
                    for (b in 0 until melBins) {
                        // Exact openWakeWord normalization: spec / 10 + 2
                        frame[b] = rawOut[base + b] / 10.0f + 2.0f
                    }
                    melBuffer.add(frame)
                }
            }
        }
        while (melBuffer.size > melMaxFrames) {
            melBuffer.removeAt(0)
        }

        if (melBuffer.size < 76) return 0f
        // Run embedding_model on the latest 76x32 mel window
        val embedFlat = FloatArray(76 * melBins)
        val melStart = melBuffer.size - 76
        for (i in 0 until 76) {
            System.arraycopy(melBuffer[melStart + i], 0, embedFlat, i * melBins, melBins)
        }
        val embedInputName = embedSession.inputNames.first()
        val embedTensor = OnnxTensor.createTensor(
            env,
            FloatBuffer.wrap(embedFlat),
            longArrayOf(1L, 76L, 32L, 1L)
        )
        embedTensor.use { t ->
            embedSession.run(mapOf(embedInputName to t)).use { result ->
                val emb = flattenFloats(result[0].value)
                if (emb.size >= featDim) {
                    featBuffer.add(emb.copyOfRange(0, featDim))
                }
            }
        }
        while (featBuffer.size > featMaxFrames) {
            featBuffer.removeAt(0)
        }

        if (featBuffer.size < 16) return 0f
        // Run nova.onnx on the latest 16x96 feature window
        val novaFlat = FloatArray(16 * featDim)
        val featStart = featBuffer.size - 16
        for (i in 0 until 16) {
            System.arraycopy(featBuffer[featStart + i], 0, novaFlat, i * featDim, featDim)
        }
        val novaInputName = novaSession.inputNames.first()
        val novaTensor = OnnxTensor.createTensor(
            env,
            FloatBuffer.wrap(novaFlat),
            longArrayOf(1L, 16L, 96L)
        )
        novaTensor.use { t ->
            novaSession.run(mapOf(novaInputName to t)).use { result ->
                val out = flattenFloats(result[0].value)
                return if (out.isNotEmpty()) out[0] else 0f
            }
        }
    }

    private fun flattenFloats(value: Any?): FloatArray {
        val out = ArrayList<Float>()
        fun walk(obj: Any?) {
            when (obj) {
                is FloatArray -> for (v in obj) out.add(v)
                is Array<*> -> for (item in obj) walk(item)
                is Number -> out.add(obj.toFloat())
            }
        }
        walk(value)
        return out.toFloatArray()
    }

    fun close() {
        try { melSession.close() } catch (_: Exception) {}
        try { embedSession.close() } catch (_: Exception) {}
        try { novaSession.close() } catch (_: Exception) {}
    }
}
