"""Local queue bridge. Read a JSON request on stdin and return JSON on stdout."""
import csv
import fcntl
import hashlib
import io
import json
import math
import os
import re
import sys
import tempfile
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

FIELDS = ("video_number", "topic", "workflow", "status", "title", "url", "description",
          "youtube_url", "instagram_url", "facebook_url", "x_url", "tiktok_status",
          "project", "video_file", "captions_file", "source_url", "source_id",
          "video_sha256", "other_sha256", "visual_ids")
SITES = {"youtube": ("youtube.com", "youtu.be"), "instagram": ("instagram.com",),
         "facebook": ("facebook.com", "fb.watch"), "x": ("x.com", "twitter.com")}
PACKAGE = re.compile(r"([0-9]+) - .+")
PENDING = ".queue-publication.json"


def child(parent, name):
    path = parent / name
    if not name or name in (".", "..") or Path(name).name != name or path.is_symlink():
        raise ValueError(f"Unsafe catalog path {path}")
    return path


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def replace(path, data):
    """Write a complete file before replacing the old one on the same volume."""
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
        try:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
            os.replace(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)


def encode(data):
    return (json.dumps(data, ensure_ascii=False, indent=2) + "\n").encode()


def csv_row(meta):
    def cell(value):
        text = str(value)
        return "'" + text if text.lstrip().startswith(("=", "+", "-", "@")) else text

    row = {key: cell(meta.get(key, "")) for key in FIELDS}
    row["video_number"] = f'{int(meta["video_number"]):03d}'
    return row


def read_table(table):
    rows, sources, files = {}, set(), {}
    with table.open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream, strict=True)
        if reader.fieldnames != list(FIELDS):
            raise ValueError("Unexpected videos.csv columns. Check the master CSV.")
        for row in reader:
            if None in row or None in row.values():
                raise ValueError("Malformed row in videos.csv.")
            n = row["video_number"]
            source = row["source_id"]
            if not n.isdigit() or int(n) <= 0 or n != f"{int(n):03d}" or n in rows:
                raise ValueError(f"Invalid or duplicate video number {n} in videos.csv.")
            if not source or source in sources:
                raise ValueError(f"Missing or duplicate source identity for video {n}.")
            # Include prior revisions and original files when checking the final MP4.
            for value in (source, row["video_sha256"], *row["other_sha256"].split("|")):
                if value and files.setdefault(value, n) != n:
                    raise ValueError(f"Duplicate file in videos {files[value]} and {n}.")
            sources.add(source)
            rows[n] = row
    if not rows:
        raise ValueError("Empty videos.csv. Restore the master history first.")
    return rows


def write_table(table, rows):
    # Unmodified rows already contain the spreadsheet-safe form of every cell.
    buf = io.StringIO(newline="")
    writer = csv.DictWriter(buf, FIELDS)
    writer.writeheader()
    writer.writerows(rows[n] for n in sorted(rows, key=int))
    replace(table, buf.getvalue().encode("utf-8-sig"))


def folders(root):
    result = {}
    for path in root.iterdir():
        match = PACKAGE.fullmatch(path.name)
        if not match:
            continue
        number = match[1]
        if number in result or number != f"{int(number):03d}":
            raise ValueError(f"Duplicate or invalid package number {number}.")
        if path.is_symlink() or not path.is_dir():
            raise ValueError(f"Invalid video package {path}.")
        result[number] = path
    return result


def snapshot(folder, row, check_files=False, archived=False):
    n = row["video_number"]
    meta = json.loads(child(folder, "metadata.json").read_text(encoding="utf-8"))
    if (meta.get("video_number") != int(n) or csv_row(meta) != row
            or not folder.name.startswith(n + " - ")):
        raise ValueError(f"Video {n} metadata or source identity differs from videos.csv.")
    captions = meta.get("captions_sha256", "")
    expected_video = "" if archived else f"{folder.name}/video.mp4"
    expected_srt = "" if archived or not captions else f"{folder.name}/captions.srt"
    if row["video_file"] != expected_video or row["captions_file"] != expected_srt:
        raise ValueError(f"Video {n} has a conflicting MP4 or captions path.")
    for filename, sha in (("video.mp4", row["video_sha256"]), ("captions.srt", captions)):
        file = child(folder, filename)
        if filename == "captions.srt" and not sha and not file.exists():
            continue
        if not re.fullmatch("[a-f0-9]{64}", sha) or not file.is_file() or not file.stat().st_size:
            raise ValueError(f"Video {n} has a missing file or invalid hash for {filename}.")
        if check_files and digest(file) != sha:
            raise ValueError(f"Video {n} {filename} has changed. Check its SHA-256.")
    for key in ("title", "description"):
        if not meta[key].strip() or child(folder, key + ".txt").read_text(encoding="utf-8") != meta[key] + "\n":
            raise ValueError(f"Video {n} {key} differs from its delivery metadata.")
    links = {site: row[site + "_url"] for site in SITES if row[site + "_url"]}
    copy = meta.get("platform_copy", {})
    if "platform_copy" in meta and (
            not isinstance(copy, dict) or set(copy) != {*SITES, "tiktok"} or
            any(not isinstance(v, str) or not v.strip() or "\0" in v for v in copy.values())):
        raise ValueError(f"Video {n} needs a complete set of platform captions.")
    return dict(number=n, sourceId=meta["source_id"], sha256=meta["video_sha256"],
                captionsSha256=captions, path=str(folder / "video.mp4"), title=meta["title"],
                description=meta["description"], url=meta["url"], platformCopy=copy,
                published=meta["status"] == "published", links=links)


def scan(root, rows, verify_number=None):
    packages = folders(root)
    videos = {}
    for n in sorted(rows, key=int):
        row = rows[n]
        if not row["video_file"]:
            if row["status"] not in ("published", "in progress") or row["captions_file"]:
                raise ValueError(f"Missing active file paths for video {n}.")
            continue
        folder = packages.pop(n, None)
        if folder is None or row["status"] not in ("final", "published", "preview"):
            raise ValueError(f"Check the package and status of video {n} against videos.csv.")
        video = snapshot(folder, row, n == verify_number)
        if row["status"] != "preview":
            videos[n] = video
    if packages:
        raise ValueError(f"Unindexed or conflicting video package {next(iter(packages))}.")
    return videos


def check_identity(expected, current):
    if expected.get("platformCopy", {}) != current["platformCopy"]:
        raise ValueError(f'Video {current["number"]} platform captions changed. Review it again.')
    for field in ("number", "sourceId", "sha256", "captionsSha256", "path", "title", "description", "url"):
        if expected.get(field, "") != current[field]:
            raise ValueError(f'Video {current["number"]} changed since scheduling ({field}). Review it again.')
    if expected.get("published") and not current["published"]:
        raise ValueError("Published video unexpectedly reverted to final.")
    for site, url in expected.get("links", {}).items():
        if current["links"].get(site) != url:
            raise ValueError(f"Previously confirmed {site} link is missing or changed.")


def changes(row, links, complete, archive):
    if archive and not complete:
        raise ValueError("Finish publication before archiving the package.")
    result = {}
    for site, url in links.items():
        if site not in SITES:
            raise ValueError("The queue only records YouTube, Instagram, Facebook and X.")
        parsed = urlsplit(url)
        host = (parsed.hostname or "").removeprefix("www.").removeprefix("m.")
        if (parsed.scheme != "https" or host not in SITES[site] or parsed.username is not None
                or parsed.port not in (None, 443) or not parsed.path.strip("/")
                or re.search(r"[\s\x00-\x1f]", url)):
            raise ValueError(f"Invalid public {site} link.")
        field = site + "_url"
        if row[field] and row[field] != url:
            raise ValueError(f"Video {row['video_number']} already has a different {site} link.")
        result[field] = url
    if complete:
        result["status"] = "published"
    if archive:
        result.update(video_file="", captions_file="")
    return result


def archive_folder(root, name):
    return child(child(child(root.parent, "05 Archive"), "Published"), name)


def update_viewer(root, number, archive):
    # Preserve the delivery tool's styling, other cards and any user customizations.
    viewer = child(root, "Watch.html")
    if not viewer.exists():
        return
    page = viewer.read_text(encoding="utf-8")
    tag = re.compile(rf"(<b>{number}</b>\s*)(?:final|published)(?=</div>)")

    def update(match):
        article = match[0]
        if not tag.search(article):
            return article
        return "" if archive else tag.sub(r"\g<1>published", article)

    updated = re.sub(r"<article>.*?</article>", update, page, flags=re.S)
    if updated != page:
        replace(viewer, updated.encode())


def finish(root, table, rows, journal, *, replay=True):
    """Roll a committed update forward after any interruption, without replacing
    changes to unrelated rows made by another catalog writer in the meantime."""
    tx = json.loads(journal.read_text(encoding="utf-8"))
    before = tx["before"]
    number = before["video_number"]
    name = tx["folder"]
    folder = child(root, name)
    if (not PACKAGE.fullmatch(name) or not name.startswith(number + " - ")
            or before["video_file"] != f"{name}/video.mp4"):
        raise ValueError("Unexpected queue transaction folder.")
    archive = tx["archive"]
    delta = changes(before, tx["links"], tx["complete"], archive)
    after = {**before, **delta}
    if rows.get(number) not in (before, after):
        raise ValueError(f"Video {number} changed during the pending publication update.")
    if archive:
        target = archive_folder(root, name)
        if target.exists():
            if folder.exists() or not target.is_dir():
                raise ValueError(f"Archive conflict for video {number}.")
            folder = target
    file = child(folder, "metadata.json")
    meta = json.loads(file.read_text(encoding="utf-8"))
    meta_row = csv_row(meta)
    if meta_row not in (before, after):
        raise ValueError(f"Video {number} metadata changed during the pending update.")
    if replay:
        # The package might already be in Published, or its metadata might
        # have been replaced just before the rename. Re-hash it where it is.
        # The CSV carries the MP4 hash only, so retain the SRT hash separately.
        verified = snapshot(folder, meta_row, check_files=True, archived=not meta_row["video_file"])
        if verified["captionsSha256"] != tx.get("captions_sha256", ""):
            raise ValueError(f"Video {number} captions changed during the pending update.")
        if verified["platformCopy"] != tx.get("platform_copy", {}):
            raise ValueError(f"Video {number} platform captions changed during the pending update.")
    if meta_row != after:
        replace(file, encode({**meta, **delta}))
    if archive and folder != target:
        folder.rename(target)
    if rows[number] != after:
        rows[number] = after
        write_table(table, rows)
    if tx["complete"]:
        update_viewer(root, number, archive)
    journal.unlink()


def post_id(site, url):
    parsed = urlsplit(url or "")
    host = (parsed.hostname or "").removeprefix("www.").removeprefix("m.")
    if host not in SITES[site]:
        return ""
    query = parse_qs(parsed.query)
    return query.get("v", [None])[0] or parsed.path.rstrip("/").split("/")[-1]


def cache_metrics(root, rows, posts):
    """Keep only public post IDs in the catalog and numerical data, never account or viewer details."""
    linked = {(site, post_id(site, row[site + "_url"])) for row in rows.values()
              for site in SITES if row[site + "_url"]}
    folder = child(child(root.parent, "03 Projects"), "Performance")
    path = child(folder, "reaction-studio.json")
    old = json.loads(path.read_text()) if path.is_file() else []
    points = {}
    for p in old + posts:
        site = p["platform"]
        if site not in SITES:
            continue
        key = next((key for key in (p.get("id"), post_id(site, p.get("url")))
                    if key and (site, key) in linked), None)
        if key is None:
            continue
        clean = {k: p[k] for k in ("published", "fetched", "views", "likes", "comments", "watch_sec", "duration_sec")
                 if type(p.get(k)) in (int, float) and math.isfinite(p[k]) and p[k] >= 0}
        if "fetched" not in clean or "views" not in clean:
            continue
        # Capture the most recent observation per age band for later comparison.
        age = (clean["fetched"] - clean.get("published", clean["fetched"])) / 86400
        slot = (site, key, next((d for d in (1, 2, 7, 8, 28, 29) if age < d), 0))
        if clean["fetched"] >= points.get(slot, {}).get("fetched", 0):
            points[slot] = dict(platform=site, id=key, **clean)
    if points or old:
        folder.mkdir(parents=True, exist_ok=True)
        replace(path, encode(list(points.values())))


def execute(root, request):
    table = child(root.parent, "videos.csv")
    if any(root.glob(".catalog-*/ready.json")):
        raise ValueError("An interrupted video delivery needs to finish before queueing.")
    rows = read_table(table)
    if request["action"] == "metrics":
        return cache_metrics(root, rows, request["posts"])
    journal = child(root, PENDING)
    if journal.exists():
        finish(root, table, rows, journal)
    action = request["action"]
    if action == "scan":
        return list(scan(root, rows).values())
    if action not in ("verify", "record"):
        raise ValueError("Unknown queue action.")
    expected = request["video"]
    number = expected["number"]
    current = scan(root, rows, number).get(number)
    row = rows.get(number)
    if current is None:
        # The app may have been closed after moving the package and before
        # saving acknowledgement. Confirm the identical archive on a retry.
        if not (action == "record" and request["archive"] and request["complete"]
                and row and row["status"] == "published" and not row["video_file"]):
            raise ValueError(f"Video {number} is no longer in the ready folder.")
        old = child(root, Path(expected["path"]).parent.name)
        archived = archive_folder(root, old.name)
        done = snapshot(archived, row, check_files=True, archived=True)
        check_identity(expected, dict(done, path=str(old / "video.mp4")))
        if changes(row, request["links"], True, True).items() <= row.items():
            return
        raise ValueError("An archived package cannot accept additional links.")
    check_identity(expected, current)
    if action == "verify":
        return current
    links, complete, archive = request["links"], request["complete"], request["archive"]
    delta = changes(row, links, complete, archive)
    if delta.items() <= row.items():
        return
    folder = Path(current["path"]).parent
    if complete:
        child(root, "Watch.html")
    if archive:
        dest = archive_folder(root, folder.name)
        dest.parent.mkdir(parents=True, exist_ok=True)
        if number in folders(dest.parent) or dest.parent.stat().st_dev != root.stat().st_dev:
            raise ValueError(f"Conflicting archive location for video {number}.")
    tx = dict(before=row, folder=folder.name, links=links, complete=complete, archive=archive,
              captions_sha256=current["captionsSha256"], platform_copy=current["platformCopy"])
    replace(journal, encode(tx))
    finish(root, table, rows, journal, replay=False)


def run(request):
    ready = Path(request["readyPath"]).expanduser()
    if not ready.is_absolute() or ready.is_symlink():
        raise ValueError("Select the original Ready to Post folder.")
    root = ready.resolve(strict=True)
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        # Opportunistic metric samples should never wait on a pending publication.
        flags = fcntl.LOCK_EX | (fcntl.LOCK_NB if request.get("action") == "metrics" else 0)
        fcntl.flock(fd, flags)
        return execute(root, request)
    finally:
        os.close(fd)


if __name__ == "__main__":
    try:
        print(json.dumps(run(json.load(sys.stdin))))
    except (ValueError, OSError, KeyError, TypeError, AttributeError, csv.Error) as exc:
        sys.exit(f"Posting queue stopped. {exc}")
