"""The app features the admin dashboard can switch off. Every feature is on until switched off.

The app keeps the same keys (app/lib/core/features.dart) and treats a key it doesn't get as on.
"""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class Feature:
    key: str
    label: str
    group: str


FEATURES: tuple[Feature, ...] = (
    Feature("source.download", "Download from a link", "What you react to"),
    Feature("source.text", "Write something", "What you react to"),
    Feature("source.photos", "Import from Photos", "What you react to"),
    Feature("source.files", "Import from Files", "What you react to"),
    Feature("source.screen", "Mirror your computer screen", "What you react to"),
    Feature("studio.teleprompter", "Teleprompter", "Recording"),
    Feature("edit.autocut", "AutoCut", "Editor tools"),
    Feature("edit.clipper", "AI clipper", "Editor tools"),
    Feature("edit.sounds", "Sounds", "Editor tools"),
    Feature("edit.effects", "Effects", "Editor tools"),
    Feature("edit.cover", "Cover", "Editor tools"),
    Feature("edit.layout", "Layout", "Editor tools"),
    Feature("edit.video", "Video", "Editor tools"),
    Feature("edit.captions", "Captions", "Editor tools"),
    Feature("edit.text", "Text", "Editor tools"),
    Feature("edit.media", "Media", "Editor tools"),
    Feature("edit.zoom", "Zoom", "Editor tools"),
    Feature("edit.adjust", "Adjust", "Editor tools"),
    Feature("edit.background", "Background", "Editor tools"),
    Feature("edit.audio", "Audio", "Editor tools"),
    Feature("post.instagram", "Instagram", "Posting"),
    Feature("post.facebook", "Facebook", "Posting"),
    Feature("post.youtube", "YouTube", "Posting"),
    Feature("post.x", "X", "Posting"),
    Feature("post.tiktok", "TikTok", "Posting"),
    Feature("post.covers", "Custom video covers", "Posting"),
    Feature("queue.enabled", "Publishing queue", "Mac publishing queue"),
    Feature("queue.schedule", "Scheduled publishing", "Mac publishing queue"),
    Feature("queue.calendar", "Calendar view", "Mac publishing queue"),
    Feature("queue.archive", "Archive after posting", "Mac publishing queue"),
    Feature("ai.elevenlabs", "ElevenLabs", "AI services"),
    Feature("ai.fal", "fal.ai", "AI services"),
    Feature("ai.claude", "Claude", "AI services"),
    Feature("ai.heygen", "HeyGen", "AI services"),
    Feature("ai.acrcloud", "ACRCloud", "AI services"),
    Feature("stats.sync", "Send your channels' numbers here", "Dashboard"),
    Feature("stats.x", "Include X (X bills every read)", "Dashboard"),
)

KEYS = frozenset(f.key for f in FEATURES)


def resolve(stored: dict[str, bool]) -> dict[str, bool]:
    """Every feature's state: what was stored, otherwise on."""
    return {f.key: bool(stored.get(f.key, True)) for f in FEATURES}


def groups() -> dict[str, list[Feature]]:
    out: dict[str, list[Feature]] = {}
    for f in FEATURES:
        out.setdefault(f.group, []).append(f)
    return out
