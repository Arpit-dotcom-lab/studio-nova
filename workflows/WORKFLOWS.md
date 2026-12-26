# NOVA by Arpit — Antigravity-Style Workflow Blueprint

This workspace mirrors how **NOVA** plans, executes, confirms, and verifies multi-step actions just like Antigravity IDE — both directly on your phone and live inside Antigravity via `ide-bridge/nova_ide_bridge.py`.

## Workflow Modes in NOVA
1. **Agent Workflow (`agent`, default):** Plans multi-step requests (`report_workflow_plan` → `update_workflow_step` → verify), streams a live checklist to the in-app **Workflow Panel**, the **Siri Floating Glass Capsule**, and optionally Antigravity IDE.
2. **Fast Chat (`fast`):** Instant 1–2 sentence answers and quick single actions.
3. **Text & Files (`text`):** Quiet typing + auto-optimized Photos / PDF / Text analysis + PDF creation.

## Flow Architecture

```mermaid
flowchart LR
    Wake["Wake ('Nova' / Custom Name)"] --> Capture["40ms AEC Mic + 2.2s Pre-Roll"]
    Capture --> Live["Gemini 4 Live Duplex"]
    Live --> Plan["report_workflow_plan"]
    Plan --> Tools["Execute Device Tools"]
    Tools --> Safety{"Confirmation Gate?\n(Call / Message / Delete)"}
    Safety -->|Yes| Ask["Spoken + UI Confirm"]
    Ask -->|Approved| Run["Execute + Verify"]
    Safety -->|No| Run
    Run --> Update["update_workflow_step"]
    Update --> Viewer["Phone UI + Floating Pill + Antigravity IDE"]
```

## Available Device & System Tools
- **Communication (Confirmed):** `find_contact`, `send_message` (WhatsApp / SMS / Email), `make_call`
- **Hardware & Media:** `toggle_flashlight`, `control_volume`, `control_media`, `set_sound_mode`, `play_music`, `open_camera`
- **Navigation & Schedule:** `navigate_maps`, `add_calendar_event`, `set_alarm_or_timer`
- **Documents & Notes:** `create_pdf` (saved in `Downloads/NOVA/`), `open_pdf`, `create_note`, `search_files`
- **System & Direct Redirects:** `get_device_status`, `open_system_panel` (direct redirects to Wi-Fi, Bluetooth, Display, DND, App Permissions, Overlay, Battery Optimization, Default Assistant), `open_app`, `open_website`, `go_to_sleep`

## Connect Phone to Antigravity IDE (Live Viewing)
1. Open `/Users/arpitkumar/.gemini/antigravity/scratch/nova` as your workspace in Antigravity IDE.
2. Run in terminal:
   `python3 ide-bridge/nova_ide_bridge.py`
3. Copy the printed Wi-Fi URL (e.g. `http://192.168.1.x:8765`) into **NOVA Settings → Antigravity IDE Connection → Save & Test**.
4. Open [latest_workflow.md](file:///Users/arpitkumar/.gemini/antigravity/scratch/nova/workflows/live_runs/latest_workflow.md) in the IDE or browse `http://localhost:8765`.
