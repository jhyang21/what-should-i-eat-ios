"""Fetch Yelp's own star and logo images into WSIEDesign's asset catalog.

    python3 -I -B scripts/fetch_yelp_assets.py
    python3 -I -B scripts/fetch_yelp_assets.py --cache-key

XcodeGen runs this before it writes the project (`preGenCommand` in
project.yml). `--cache-key` prints `key=yelp-<pin>-<pin>` for a
workflow's GITHUB_OUTPUT; the workflows cache .yelp-cache/ under that
key, and this script still checks a cached zip against its pin. Yelp's
licence keeps its files out of this public repo, so the build fetches
them (DesignDoc.md, section 2, Yelp assets).

The zips are untrusted input. Only the members named in the tables below
are read, each is size-checked, and each is written under a name this
script chooses, so no path inside a zip decides where a file lands.

Input:  the two zips, cached in .yelp-cache/ (git ignores it).
Output: Packages/WSIEKit/Sources/WSIEDesign/Resources/Yelp.xcassets/ (git
        ignores it).

Standard library only.
"""

import hashlib
import http.client
import io
import json
import shutil
import sys
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CACHE = ROOT / ".yelp-cache"
CATALOG = ROOT / "Packages" / "WSIEKit" / "Sources" / "WSIEDesign" / "Resources" / "Yelp.xcassets"

TERMS = "https://terms.yelp.com/developers/display_requirements/"
API_TERMS = "https://terms.yelp.com/developers/api_terms/"

STARS_URL = "https://terms.yelp.com/wp-content/uploads/2024/08/ReviewRibbon_v2.zip"
STARS_SHA256 = "3c71600fd5caaf06581e137544700effff69913df1a8d5b5528a5edd0408ff8d"
LOGOS_URL = ("https://s3-media0.fl.yelpcdn.com/assets/srv0/yelp_large_assets/3946379ffa69/"
             "assets/img/cookbook/yelp_logos.zip")
LOGOS_SHA256 = "87e1e12ddc91a4c6a7d254898db0b044bd9d5ec14a90e51f6c0b45aeec97144d"

# The largest member in either zip is under 40 KB; a member over this is not
# Yelp's art.
MAX_MEMBER_BYTES = 1_000_000
DOWNLOAD_TIMEOUT = 60

# Yelp's file name for each rating, in half stars from 0 to 5: index i is
# i / 2 stars. The names are uneven ("half" is 0.5, "2_1_half" is 1.5), so
# each one is listed; WSIEYelpArt.starsAssetName(rating:) reads the same
# index. iPhone only, so @2x and @3x.
STAR_STEPS = ["0", "half", "1", "2_1_half", "2", "2_half", "3", "3_half", "4", "4_half", "5"]
STAR_SCALES = ("2x", "3x")
STAR_SIZE = "medium_20"  # 20 pt tall, WSIESize.providerArtHeight


LOGO_ASSET = "yelp-logo"
LOGO_LIGHT = "yelp_logos/Logo/Light bg/RGB/yelp_logo.svg"
LOGO_DARK = "yelp_logos/Logo/Dark bg/RGB/yelp_logo_dark_bg.svg"


class FetchError(Exception):
    pass


def star_member(step, scale):
    return f"ReviewRibbon_v2/iOS/{STAR_SIZE}/Review_Ribbon_{STAR_SIZE}_{step}@{scale}.png"


def sources():
    """(url, pinned sha256, {asset name: [(zip member, written file name, Contents.json image entry)]})."""
    stars = {}
    for half_stars, step in enumerate(STAR_STEPS):
        name = f"yelp-stars-{half_stars}"
        stars[name] = [(star_member(step, scale), f"{name}@{scale}.png",
                        {"idiom": "universal", "scale": scale}) for scale in STAR_SCALES]
    logos = {LOGO_ASSET: [
        (LOGO_LIGHT, f"{LOGO_ASSET}.svg", {"idiom": "universal"}),
        (LOGO_DARK, f"{LOGO_ASSET}-dark.svg",
         {"idiom": "universal", "appearances": [{"appearance": "luminosity", "value": "dark"}]}),
    ]}
    return [(STARS_URL, STARS_SHA256, stars), (LOGOS_URL, LOGOS_SHA256, logos)]


def fail(url, what):
    return FetchError(
        f"{what} ({url}). The build needs Yelp's own images and never commits them "
        f"(DesignDoc.md, section 2, Yelp assets). Read Yelp's terms again ({TERMS}, {API_TERMS}) "
        f"before you change a pinned SHA-256 in scripts/fetch_yelp_assets.py.")


def download(url):
    request = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (build asset fetch)"})
    with urllib.request.urlopen(request, timeout=DOWNLOAD_TIMEOUT) as response:
        return response.read()


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def zip_bytes(url, pinned):
    """The zip from the cache when it matches the pin, else from Yelp."""
    cached = CACHE / Path(url).name
    if cached.is_file():
        data = cached.read_bytes()
        if sha256(data) == pinned:
            return data
    try:
        data = download(url)
    except (OSError, http.client.HTTPException) as error:  # URLError is an OSError
        raise fail(url, f"could not download Yelp's zip: {error!r}") from error
    if (got := sha256(data)) != pinned:
        raise fail(url, f"Yelp's zip changed: SHA-256 {got}, pinned {pinned}")
    CACHE.mkdir(exist_ok=True)
    cached.write_bytes(data)
    return data


def member(archive, name, url):
    try:
        info = archive.getinfo(name)
    except KeyError:
        raise fail(url, f"Yelp's zip has no {name}") from None
    if info.file_size > MAX_MEMBER_BYTES:
        raise fail(url, f"{name} is {info.file_size} bytes, over {MAX_MEMBER_BYTES}")
    return archive.read(info)


def dumps(obj):
    return json.dumps(obj, indent=2, sort_keys=True) + "\n"


def catalog_files():
    """{path inside the catalog: bytes} for every file. Every download,
    pin and member check runs here, before the catalog on disk changes."""
    info = {"author": "xcode", "version": 1}
    out = {"Contents.json": dumps({"info": info}).encode()}
    for url, pinned, assets in sources():
        with zipfile.ZipFile(io.BytesIO(zip_bytes(url, pinned))) as archive:
            for name, files in assets.items():
                images = []
                for zip_member, filename, entry in files:
                    out[f"{name}.imageset/{filename}"] = member(archive, zip_member, url)
                    images.append({**entry, "filename": filename})
                properties = {"template-rendering-intent": "original"}
                if filename.endswith(".svg"):
                    properties["preserves-vector-representation"] = True
                out[f"{name}.imageset/Contents.json"] = dumps(
                    {"info": info, "images": images, "properties": properties}).encode()
    return out


def write_catalog(files):
    """Make the catalog on disk hold exactly `files`. It is updated in
    place: on Windows a folder just written or deleted often cannot be
    renamed or made again while the virus scanner holds it."""
    if CATALOG.exists():
        for path in sorted(CATALOG.rglob("*"), reverse=True):
            relative = path.relative_to(CATALOG).as_posix()
            if path.is_dir() and not any(name.startswith(relative + "/") for name in files):
                shutil.rmtree(path)
            elif path.is_file() and relative not in files:
                path.unlink()
    for relative, data in files.items():
        path = CATALOG / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        if not path.is_file() or path.read_bytes() != data:
            path.write_bytes(data)


def cache_key():
    return "yelp-" + "-".join(pin for _, pin, _ in sources())


def main(argv=None):
    args = sys.argv[1:] if argv is None else argv
    if args == ["--cache-key"]:
        print(f"key={cache_key()}")
        return 0
    if args:
        print("usage: fetch_yelp_assets.py [--cache-key]", file=sys.stderr)
        return 2
    try:
        files = catalog_files()
    except FetchError as error:
        print(f"error: fetch_yelp_assets: {error}", file=sys.stderr)
        return 1
    write_catalog(files)
    sets = sum(name.endswith(".imageset/Contents.json") for name in files)
    print(f"Yelp assets: {sets} image sets in {CATALOG.relative_to(ROOT).as_posix()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
