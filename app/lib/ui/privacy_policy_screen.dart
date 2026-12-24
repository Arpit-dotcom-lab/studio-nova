import 'package:material_ui/material_ui.dart';

class PrivacyPolicyScreen extends StatelessWidget {
  const PrivacyPolicyScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Privacy Policy (Plain Words)')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: const [
          _PolicyBanner(
            title: 'Important Free-Tier & Region Warning',
            body:
                '• Adults 18+ only.\n'
                '• Do not use this app in the EEA, Switzerland, or the UK.\n'
                '• If you use a free Google Gemini API key, Google states that your prompts, audio, and replies may be used to improve Google products and reviewed by human reviewers. Never share passwords, banking details, medical info, or confidential client files.',
            isWarning: true,
          ),
          SizedBox(height: 16),
          _PolicyBanner(
            title: '1. Offline Wake Word',
            body:
                'Studio Nova listens locally on your phone for "Nova". Zero audio is sent over the internet until you say the wake word or tap Talk.',
          ),
          SizedBox(height: 12),
          _PolicyBanner(
            title: '2. Your Own Gemini API Key',
            body:
                'Your Gemini API key is encrypted inside Android Keystore on your phone. Studio Nova talks directly to Google Gemini — we have no server and never collect your key or conversations.',
          ),
          SizedBox(height: 12),
          _PolicyBanner(
            title: '3. Delete Your Data Anytime',
            body:
                'Open Settings → Delete My Data to immediately erase your API key, local notes, response-time logs, and preferences from your device.',
          ),
        ],
      ),
    );
  }
}

class _PolicyBanner extends StatelessWidget {
  const _PolicyBanner({
    required this.title,
    required this.body,
    this.isWarning = false,
  });

  final String title;
  final String body;
  final bool isWarning;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isWarning ? scheme.errorContainer.withValues(alpha: 0.35) : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isWarning ? scheme.error.withValues(alpha: 0.6) : scheme.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(body, style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.45)),
        ],
      ),
    );
  }
}
