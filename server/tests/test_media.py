from __future__ import annotations

import shutil

from app.media import (
    cpu_limit,
    ensure_ios_compatible,
    ffmpeg_threads,
    moov_before_mdat,
    probe,
    x264_preset,
)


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


def _cgroup(tmp_path, cpu_max: str):
    root = tmp_path / "cgroup"
    root.mkdir()
    (root / "cpu.max").write_text(cpu_max + "\n")
    return root


def test_cpu_limit_reads_the_container_quota(tmp_path):
    # Render's free plan: 0.1 CPU.
    assert cpu_limit(_cgroup(tmp_path, "10000 100000")) == 0.1


def test_cpu_limit_is_none_without_a_quota(tmp_path):
    assert cpu_limit(_cgroup(tmp_path, "max 100000")) is None
    assert cpu_limit(tmp_path / "missing") is None


def test_ffmpeg_threads_follow_the_quota_not_the_host(tmp_path):
    assert ffmpeg_threads({}, _cgroup(tmp_path, "10000 100000")) == 1
    (tmp_path / "cgroup" / "cpu.max").write_text("250000 100000\n")
    assert ffmpeg_threads({}, tmp_path / "cgroup") == 3


def test_ffmpeg_threads_leave_the_choice_to_ffmpeg_without_a_quota(tmp_path):
    assert ffmpeg_threads({}, tmp_path / "missing") == 0


def test_ffmpeg_threads_can_be_set(tmp_path):
    assert ffmpeg_threads({"RS_FFMPEG_THREADS": "2"}, _cgroup(tmp_path, "10000 100000")) == 2


def test_x264_preset_is_fastest_on_a_fraction_of_a_cpu(tmp_path):
    assert x264_preset({}, _cgroup(tmp_path, "10000 100000")) == "ultrafast"
    (tmp_path / "cgroup" / "cpu.max").write_text("200000 100000\n")
    assert x264_preset({}, tmp_path / "cgroup") == "veryfast"
    assert x264_preset({}, tmp_path / "missing") == "veryfast"
    assert x264_preset({"RS_X264_PRESET": "medium"}, tmp_path / "missing") == "medium"
