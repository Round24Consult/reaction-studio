from __future__ import annotations

import shutil

from app.media import ensure_ios_compatible, moov_before_mdat, probe


def test_vp9_opus_webm_becomes_h264_aac_mp4(media_dir, tmp_path):
    src = tmp_path / "clip.webm"
    shutil.copyfile(media_dir / "vp9_opus.webm", src)
    seen: list[float] = []
    out, action = ensure_ios_compatible(src, seen.append)
    assert action == "transcode"
    assert out.suffix == ".mp4" and out.is_file() and not src.exists()
    info = probe(out)
    assert info.video_codec == "h264" and info.audio_codec == "aac"
    assert moov_before_mdat(out)
    assert all(0.0 <= p <= 1.0 for p in seen)


def test_h264_aac_mp4_is_left_untouched(media_dir, tmp_path):
    src = tmp_path / "clip.mp4"
    shutil.copyfile(media_dir / "h264_aac.mp4", src)
    before = src.read_bytes()
    out, action = ensure_ios_compatible(src)
    assert action == "none" and out == src
    assert out.read_bytes() == before


def test_h264_in_mkv_is_remuxed_not_reencoded(media_dir, tmp_path):
    src = tmp_path / "clip.mkv"
    shutil.copyfile(media_dir / "h264_aac.mkv", src)
    out, action = ensure_ios_compatible(src)
    assert action == "remux" and out.suffix == ".mp4"
    info = probe(out)
    assert info.video_codec == "h264" and info.audio_codec == "aac"
    assert moov_before_mdat(out)
