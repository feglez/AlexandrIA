#!/usr/bin/env bash
# Times the indexing of large files. A published document under 5 MB with up
# to about 1 MB of text must be searchable within 60 seconds of its approval
# (issue #9), so two files must be indexed within that time: a Markdown file
# just under 1 MB that is all text, and a PDF just under 5 MB that is mostly
# images with a few pages of text. A third file, Markdown just under 5 MB
# and all text, shows how long the worst case takes; it is not held to the
# limit. bob is trusted, so his files are approved when he submits them; the
# clock stops when librarian has stored every passage. librarian's memory is
# shown too.
#
#   docker compose up -d --wait
#   tests/smoke/large-files.sh
#
# The smoke test does not run it, because it takes minutes. It reads the
# passwords from .env and needs curl, jq, python3 and docker compose. It
# deletes the files at the end, so it can run again.
set -euo pipefail

cd "$(dirname "$0")/../.."
set -a
# shellcheck source=/dev/null
. ./.env
set +a

NEXTCLOUD_URL=${SMOKE_NEXTCLOUD_URL:-http://127.0.0.1:8080}
WATCHMAN_URL=${SMOKE_WATCHMAN_URL:-http://127.0.0.1:8081}
BOB="bob:${DEMO_BOB_PASSWORD}"
SERVICE="alexandria:${ALEXANDRIA_SERVICE_PASSWORD}"
MANUALS="$NEXTCLOUD_URL/remote.php/dav/files/alexandria/Library/Manuals"
# Seconds from the approval, and how long to wait before giving up.
LIMIT=60
WAIT=900

work=$(mktemp -d)
body="$work/body"
sampler=
published=()
cleanup() {
    if [[ -n $sampler ]]; then kill "$sampler" 2> /dev/null || true; fi
    for name in "${published[@]}"; do
        curl -sS -o /dev/null -X DELETE -u "$SERVICE" "$MANUALS/$name" || true
    done
    rm -rf "$work"
}
trap cleanup EXIT

step() { printf '\n== %s\n' "$*"; }
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    [[ -s $body ]] && cat "$body" >&2 && echo >&2
    exit 1
}

# expect STATUS CURL_ARGS...: run curl, keep the body in $body, check the status.
expect() {
    local expected=$1 status
    shift
    status=$(curl -sS -o "$body" -w '%{http_code}' "$@") || fail "curl $*"
    [[ $status == "$expected" ]] || fail "expected HTTP $expected, got $status from curl $*"
}

field() { jq -er "$1" "$body"; }

# query SQL [DATABASE]: run a query in watchman's database (or another one).
query() { docker compose exec -T postgres psql -U postgres -d "${2:-watchman}" -tAc "$1"; }

# memory: librarian's memory use in MiB, as docker stats shows it.
librarian=$(docker compose ps -q librarian)
memory() {
    docker stats --no-stream --format '{{.MemUsage}}' "$librarian" | awk '{
        value = $1; unit = value; sub(/[0-9.]+/, "", unit); sub(/[A-Za-z]+$/, "", value)
        factor = unit == "GiB" ? 1024 : unit == "KiB" ? 1 / 1024 : unit == "B" ? 1 / 1048576 : 1
        printf "%.0f\n", value * factor
    }'
}

run_id="$(date -u +%Y%m%d%H%M%S)-$RANDOM$RANDOM"
small="large-$run_id-1mb.md"
pdf="large-$run_id-5mb.pdf"
large="large-$run_id-5mb.md"

step "Writing $small, $pdf and $large"
python3 - "$work" "$small" "$pdf" "$large" << 'PY'
"""The three files. The same seed gives the same text on every run; only the
title, with the run id, makes each file new for watchman."""

import random
import sys
from pathlib import Path

MB = 1_000_000
work = Path(sys.argv[1])
small, pdf, large = sys.argv[2:]
WORDS = """
the a an of to in on for with at by from and or but not this that these those
it its they their we our you your he she his her is are was were be been has
have had can will should must may would could do does did when where while
after before because if then than so also only every each some most many any
water filter pump valve hose pipe tank boiler heater radiator thermostat timer
switch button panel display screen light lamp bulb fuse cable plug socket
battery charger motor fan belt door drawer shelf handle hinge lock key seal
washer dryer oven hob kettle toaster fridge freezer dishwasher vacuum cleaner
garden lawn mower bicycle tyre brake chain saddle helmet tool drill screw bolt
nut spanner bracket frame wall floor ceiling window roof gutter drain sink tap
temperature pressure speed power voltage current setting mode program cycle
minute hour day week month year warranty guarantee receipt invoice service
repair replace clean check open close turn press hold release remove fit
install connect disconnect adjust measure tighten loosen fill empty start stop
wait keep store use need follow read note make sure before after during until
red green blue white black small large long short warm cold hot dry wet soft
hard new old first last next main front back left right top bottom inside
outside slowly carefully gently firmly properly regularly always never often
""".split()
rng = random.Random()


def sentence():
    words = rng.choices(WORDS, k=rng.randint(6, 20))
    return " ".join(words).capitalize() + "."


def paragraph():
    if rng.random() < 0.15:
        return "\n".join(f"- {sentence()}" for _ in range(rng.randint(3, 6)))
    return " ".join(sentence() for _ in range(rng.randint(1, 8)))


def markdown(name, limit):
    """Headings, paragraphs and lists, up to just under `limit` bytes."""
    rng.seed(9)
    parts, size, section = [f"# Large file {name}"], 0, 0
    while True:
        if rng.random() < 0.1:
            section += 1
            part = f"## {section}. {sentence()[:-1]}"
        else:
            part = paragraph()
        size += len(part.encode()) + 2
        if size >= limit - 100:
            break
        parts.append(part)
    (work / name).write_text("\n\n".join(parts) + "\n")


def lines(count):
    """`count` lines of text of at most 90 characters."""
    result, line = [], ""
    for word in " ".join(sentence() for _ in range(count * 10)).split():
        if len(line) + 1 + len(word) > 90:
            result.append(line)
            line = word
        else:
            line = f"{line} {word}".strip()
    return result[:count]


def stream(data, header=""):
    return f"<< {header} /Length {len(data)} >>\nstream\n".encode() + data + b"\nendstream"


def page(text, top, image):
    """The content stream of a page: an image (if any) and lines of text."""
    escaped = (line.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)") for line in text)
    shown = " T*\n".join(f"({line}) Tj" for line in escaped)
    drawn = "q 480 0 0 360 56 420 cm /Im0 Do Q\n" if image else ""
    return f"{drawn}BT /F1 10 Tf 12 TL 56 {top} Td\n{shown}\nET\n".encode()


def pdf_file(name, limit):
    """Twenty pages with an image and a caption, then four pages of text.
    The images take all but a few kilobytes of the size."""
    rng.seed(9)
    pages = [(page([f"Large file {name}", *lines(3)], 400, True), True) for _ in range(20)]
    pages += [(page(lines(55), 760, False), False) for _ in range(4)]
    width = 400
    height = (limit - 40_000) // 20 // (width * 3)
    image = f"/Type /XObject /Subtype /Image /Width {width} /Height {height}"
    image += " /ColorSpace /DeviceRGB /BitsPerComponent 8"
    objects = [b"<< /Type /Catalog /Pages 2 0 R >>", b""]
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    kids = []
    for content, has_image in pages:
        resources = "/Font << /F1 3 0 R >>"
        if has_image:
            objects.append(stream(rng.randbytes(width * height * 3), image))
            resources += f" /XObject << /Im0 {len(objects)} 0 R >>"
        objects.append(stream(content))
        objects.append(
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << {resources} >>"
            f" /Contents {len(objects)} 0 R >>".encode()
        )
        kids.append(f"{len(objects)} 0 R")
    objects[1] = f"<< /Type /Pages /Kids [{' '.join(kids)}] /Count {len(kids)} >>".encode()
    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for number, obj in enumerate(objects, 1):
        offsets.append(len(out))
        out += f"{number} 0 obj\n".encode() + obj + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    out += b"".join(f"{offset:010d} 00000 n \n".encode() for offset in offsets)
    out += f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\n".encode()
    out += f"startxref\n{xref}\n%%EOF\n".encode()
    if not limit * 0.98 < len(out) < limit:
        raise SystemExit(f"the PDF has {len(out)} bytes")
    (work / name).write_bytes(out)


markdown(small, 1 * MB)
pdf_file(pdf, 5 * MB)
markdown(large, 5 * MB)
PY
wc -c "$work/$small" "$work/$pdf" "$work/$large" | head -3

idle=$(memory)
echo "librarian uses $idle MiB before the first file"

results=()
over=()
for name in "$small" "$pdf" "$large"; do
    step "bob submits $name, which is approved at once"
    expect 202 -u "$BOB" -F "file=@$work/$name" -F collection=Manuals \
        "$WATCHMAN_URL/api/v1/submissions"
    id=$(field .id)
    [[ $(field .status) == approved ]] || fail "status is not approved"

    # librarian's memory every second, until the file is indexed.
    (while :; do memory; sleep 1; done > "$work/memory-$name") &
    sampler=$!

    step "watchman publishes it"
    file_id=
    for _ in $(seq 60); do
        file_id=$(query "SELECT file_id FROM library_files WHERE submission_id = '$id'")
        [[ -n $file_id ]] && break
        sleep 1
    done
    [[ -n $file_id ]] || fail "$name is not published after 60 s"
    published+=("$name")

    # The passages are searchable once librarian commits them: the clock
    # stops when this loop first sees the document indexed.
    step "librarian indexes it"
    status=
    deadline=$(($(date +%s) + WAIT))
    while (($(date +%s) < deadline)); do
        status=$(query "SELECT status FROM documents WHERE file_id = $file_id" librarian)
        seen=$(date +%s.%N)
        [[ $status == indexed || $status == failed || $status == skipped ]] && break
        sleep 0.5
    done
    sleep 2
    kill "$sampler"
    wait "$sampler" 2> /dev/null || true
    sampler=
    [[ $status == indexed ]] ||
        fail "$name is '$status': $(query "SELECT error FROM documents WHERE file_id = $file_id" librarian)"

    # The containers share the host's clock, so database times and $seen
    # can be compared.
    approved=$(query "SELECT extract(epoch FROM changed_at) FROM status_history
                      WHERE submission_id = '$id' AND to_status = 'approved'")
    moved=$(query "SELECT extract(epoch FROM changed_at) FROM status_history
                   WHERE submission_id = '$id' AND to_status = 'published'")
    passages=$(query "SELECT chunks FROM documents WHERE file_id = $file_id" librarian)
    peak=$(sort -n "$work/memory-$name" | tail -1)
    after=$(memory)
    took=$(awk -v a="$approved" -v s="$seen" 'BEGIN { printf "%.1f", s - a }')
    results+=("$(awk -v a="$approved" -v m="$moved" -v took="$took" -v p="$passages" \
        -v size="$(wc -c < "$work/$name")" -v peak="$peak" -v after="$after" -v name="$name" \
        'BEGIN { printf "%-37s %9d %8d %9.1f %9.1f %10.1f %8d %9d", name, size, p, m - a, took,
                 p / took, peak, after }')")
    echo "indexed $took s after the approval"
    if [[ $name != "$large" ]] &&
        awk -v took="$took" -v limit="$LIMIT" 'BEGIN { exit !(took > limit) }'; then
        over+=("$name")
    fi
done

# Times in seconds from the approval; passages/s counts them from there too.
step "Results (librarian used $idle MiB before the first file)"
printf '%-37s %9s %8s %9s %9s %10s %8s %9s\n' file bytes passages published indexed \
    passages/s "peak MiB" "after MiB"
printf '%s\n' "${results[@]}"

step "bob's files are deleted in Nextcloud and leave the index"
for name in "${published[@]}"; do
    expect 204 -X DELETE -u "$SERVICE" "$MANUALS/$name"
done
published=()
paths="'Library/Manuals/$small', 'Library/Manuals/$pdf', 'Library/Manuals/$large'"
for _ in $(seq 60); do
    left=$(query "SELECT count(*) FROM documents WHERE path IN ($paths)" librarian)
    [[ $left == 0 ]] && break
    sleep 1
done
[[ $left == 0 ]] || fail "$left of bob's files are still in the index after 60 s"

if ((${#over[@]})); then
    fail "${over[*]} took more than $LIMIT s from the approval to the index"
fi
echo
echo "$small and $pdf were indexed within $LIMIT s of the approval."
