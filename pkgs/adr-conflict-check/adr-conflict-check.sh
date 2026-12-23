#!/usr/bin/env bash
# adr-conflict-check: validate ADR numbering in a directory.
#
# Checks performed:
#   1. Malformed filenames  – .md files whose names don't start with NNN-
#   2. Duplicate numbers    – two or more files share the same NNN prefix
#   3. Skipped numbers      – gaps in the NNN sequence (000 is reserved for
#                             the template and is excluded from gap detection);
#                             disabled by --allow-gaps
#   4. Allowed skips        – explicit legacy gaps declared by the caller
#
# Opt-in status / supersession checks (each OFF by default; 000-* template,
# README.md and index.md are never inspected):
#   --require-status                 every ADR has a Status from the closed
#                                    vocabulary proposed|accepted|rejected|
#                                    amended|superseded|deprecated
#   --require-supersession-pointer   superseded/amended/deprecated needs a
#                                    matching *Superseded-by:* / *Amended-by:* /
#                                    *Deprecated-by:* pointer to an ADR number
#   --require-bidirectional          every `supersedes:` / `amends:` claim in
#                                    ADR N has the matching back-pointer in the
#                                    ADR it names
#   --no-dangling-links              no link to a NNN-*.md that does not exist
#   --strict                         the first two checks warn and exit 0 by
#                                    default; --strict makes them errors
#
# Parsing contract: status is read from any of `*Status:*`, `**Status:**`,
# `- **Status**:`, a `| Status | x |` table row, a `## Status` heading (next
# non-blank line) or YAML frontmatter `status:`. Claims are read ONLY from a
# `## ...Supersedes/Dependencies...` section or a `| Supersedes | ... |` table
# row, never from free prose, and `*...-by:*` back-pointer lines are never
# counted as claims. Fenced code blocks are ignored.
#
# Exit 0 on success, exit 1 if any violation is found.

set -euo pipefail

# ── defaults ────────────────────────────────────────────────────────────────
ADR_DIR="docs/internal/decisions"
ALLOW_SKIPPED_RAW=""
ALLOW_GAPS=0
REQUIRE_STATUS=0
REQUIRE_POINTER=0
REQUIRE_BIDIR=0
NO_DANGLING=0
STRICT=0

# ── argument parsing ─────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
  --adr-dir)
    ADR_DIR="$2"
    shift 2
    ;;
  --adr-dir=*)
    ADR_DIR="${1#--adr-dir=}"
    shift
    ;;
  --allow-skipped)
    ALLOW_SKIPPED_RAW="$2"
    shift 2
    ;;
  --allow-skipped=*)
    ALLOW_SKIPPED_RAW="${1#--allow-skipped=}"
    shift
    ;;
  --allow-gaps)
    ALLOW_GAPS=1
    shift
    ;;
  --require-status)
    REQUIRE_STATUS=1
    shift
    ;;
  --require-supersession-pointer)
    REQUIRE_POINTER=1
    shift
    ;;
  --require-bidirectional)
    REQUIRE_BIDIR=1
    shift
    ;;
  --no-dangling-links)
    NO_DANGLING=1
    shift
    ;;
  --strict)
    STRICT=1
    shift
    ;;
  -h | --help)
    echo "Usage: adr-conflict-check [--adr-dir <path>] [--allow-skipped <csv>] [--allow-gaps]"
    echo "                          [--require-status] [--require-supersession-pointer]"
    echo "                          [--require-bidirectional] [--no-dangling-links] [--strict]"
    echo ""
    echo "Options:"
    echo "  --adr-dir <path>  Directory containing ADR files (default: docs/internal/decisions)"
    echo "  --allow-skipped <csv>  Comma-separated ADR numbers allowed to be missing (e.g. 017,018,024)"
    echo "  --allow-gaps      Do not require a contiguous sequence; duplicates and malformed names still fail"
    echo "  --require-status  Every ADR needs a Status from: proposed accepted rejected amended superseded deprecated"
    echo "  --require-supersession-pointer  superseded/amended/deprecated needs a *Superseded-by:*/*Amended-by:*/*Deprecated-by:* pointer"
    echo "  --require-bidirectional  supersedes:/amends: claims need a back-pointer in the named ADR (always an error)"
    echo "  --no-dangling-links  Links to a nonexistent NNN-*.md are errors"
    echo "  --strict          Make --require-status and --require-supersession-pointer errors instead of warnings"
    exit 0
    ;;
  *)
    echo "adr-conflict-check: unknown argument: $1" >&2
    echo "Run 'adr-conflict-check --help' for usage." >&2
    exit 1
    ;;
  esac
done

declare -A allowed_skipped=()
if [[ -n $ALLOW_SKIPPED_RAW ]]; then
  IFS=',' read -r -a allowed_parts <<<"$ALLOW_SKIPPED_RAW"
  for raw_part in "${allowed_parts[@]}"; do
    part="$(printf '%s' "$raw_part" | tr -d '[:space:]')"
    [[ -z $part ]] && continue

    if [[ ! $part =~ ^[0-9]{3}$ ]]; then
      echo "adr-conflict-check: invalid allowed skipped ADR number: $part" >&2
      echo "Expected zero-padded 3-digit numbers, e.g. 017,018,024" >&2
      exit 1
    fi

    dec=$((10#$part))
    if [[ $dec -eq 0 ]]; then
      echo "adr-conflict-check: 000 cannot be listed in --allow-skipped" >&2
      exit 1
    fi

    allowed_skipped["$dec"]=1
  done
fi

# ── resolve directory ────────────────────────────────────────────────────────
if [[ ! -d $ADR_DIR ]]; then
  echo "adr-conflict-check: directory not found: $ADR_DIR" >&2
  echo "Set --adr-dir to the correct path for your project." >&2
  exit 1
fi

# ── collect .md files ────────────────────────────────────────────────────────
# Use find so we work correctly regardless of shell glob settings.
mapfile -t md_files < <(find "$ADR_DIR" -maxdepth 1 -name "*.md" -type f | sort)

if [[ ${#md_files[@]} -eq 0 ]]; then
  echo "adr-conflict-check: no .md files found in $ADR_DIR"
  exit 0
fi

# ── classify files ───────────────────────────────────────────────────────────
# Associative map: number (decimal, no leading zeros) -> space-separated basenames
declare -A num_to_files=()
malformed=()

for f in "${md_files[@]}"; do
  base="$(basename "$f")"

  # Skip structural markdown files that are not ADR records.
  [[ $base == "README.md" || $base == "index.md" ]] && continue

  # Extract leading NNN (exactly 3 digits).
  if [[ $base =~ ^([0-9]{3})- ]]; then
    raw="${BASH_REMATCH[1]}"
    num=$((10#$raw)) # strip leading zeros for arithmetic; use decimal base
    key="$raw"       # keep zero-padded key for display consistency
    if [[ -v num_to_files["$key"] ]]; then
      num_to_files["$key"]+=$'\n'"$base"
    else
      num_to_files["$key"]="$base"
    fi
  else
    malformed+=("$base")
  fi
done

# ── check 1: malformed filenames ─────────────────────────────────────────────
errors=0

if [[ ${#malformed[@]} -gt 0 ]]; then
  echo "ERROR: Malformed ADR filenames in $ADR_DIR (must start with NNN-, e.g. 042-my-decision.md):"
  for f in "${malformed[@]}"; do
    echo "  $f"
  done
  echo ""
  errors=1
fi

# ── check 2: duplicate numbers ───────────────────────────────────────────────
declare -a dup_lines=()
for key in "${!num_to_files[@]}"; do
  files_for_key="${num_to_files[$key]}"
  count=$(printf '%s\n' "$files_for_key" | wc -l)
  if [[ $count -gt 1 ]]; then
    dup_lines+=("  $key -> ${files_for_key//$'\n'/ }")
  fi
done

if [[ ${#dup_lines[@]} -gt 0 ]]; then
  echo "ERROR: Duplicate ADR numbers found in $ADR_DIR:"
  printf '%s\n' "${dup_lines[@]}" | sort
  echo ""
  errors=1
fi

# ── check 3: skipped numbers ─────────────────────────────────────────────────
# Build sorted list of all *real* ADR numbers (excluding 000, the template slot).
declare -a real_nums=()
for key in "${!num_to_files[@]}"; do
  n=$((10#$key))
  [[ $n -eq 0 ]] && continue # 000 is always the template – skip
  real_nums+=("$n")
done

if [[ $ALLOW_GAPS -eq 0 && ${#real_nums[@]} -gt 0 ]]; then
  # Sort numerically
  mapfile -t sorted_nums < <(printf '%s\n' "${real_nums[@]}" | sort -n)

  min="${sorted_nums[0]}"
  max="${sorted_nums[-1]}"

  # Build a quick lookup set
  declare -A num_set=()
  for n in "${sorted_nums[@]}"; do
    num_set["$n"]=1
  done

  gaps=()
  for ((i = min; i <= max; i++)); do
    if [[ ! -v num_set["$i"] && ! -v allowed_skipped["$i"] ]]; then
      # Format as 3-digit zero-padded for display
      gaps+=("$(printf '%03d' "$i")")
    fi
  done

  if [[ ${#gaps[@]} -gt 0 ]]; then
    echo "ERROR: Skipped ADR numbers in $ADR_DIR (every number must have a file,"
    echo "       including rejected/superseded ADRs):"
    echo "  Missing: ${gaps[*]}"
    echo ""
    errors=1
  fi
fi

# ── status / supersession checks (opt-in) ────────────────────────────────────
# parse_adr FILE prints tab-separated records, one per fact:
#   status<TAB>word            first status found (word may be empty)
#   claim<TAB>kind<TAB>NNN     kind = superseded|amended: this ADR supersedes/amends NNN
#   ptr<TAB>kind<TAB>NNN       kind = superseded|amended|deprecated: this ADR is <kind> by NNN
#   link<TAB>file              relative link to a NNN-*.md file
parse_adr() {
  awk '
    function emit_nums(s, rec,   n) {
      while (match(s, /[0-9]+/)) {
        if (RLENGTH == 3) print rec "\t" substr(s, RSTART, 3)
        s = substr(s, RSTART + RLENGTH)
      }
    }
    function norm(l,   n) {
      n = tolower(l)
      if (n ~ /^[ \t]*\|/) { sub(/^[ \t]*\|[ \t]*/, "", n); sub(/[ \t]*\|[ \t]*/, ": ", n) }
      gsub(/[*_`]/, "", n)
      sub(/^[ \t]*[-+][ \t]+/, "", n)
      sub(/^[ \t]+/, "", n)
      return n
    }
    function status_word(v) {
      sub(/^[ \t]+/, "", v)
      if (match(v, /^[a-z]+/)) return substr(v, 1, RLENGTH)
      return ""
    }
    NR == 1 && $0 == "---" { fm = 1; next }
    fm {
      if ($0 == "---") { fm = 0; next }
      l = tolower($0)
      if (l ~ /^status:/ && !have) { sub(/^status:/, "", l); print "status\t" status_word(l); have = 1 }
      next
    }
    /^[ \t]*(```|~~~)/ { fence = !fence; next }
    fence { next }
    {
      line = $0
      # links (any line)
      rest = line
      while (match(rest, /\]\([^)]*\)/)) {
        t = substr(rest, RSTART + 2, RLENGTH - 3)
        rest = substr(rest, RSTART + RLENGTH)
        sub(/#.*/, "", t); sub(/^\.\//, "", t); gsub(/%20/, " ", t)
        if (t !~ /\// && t ~ /^[0-9][0-9][0-9]-.*\.md$/) print "link\t" t
      }
      if (line ~ /^#+[ \t]/) {
        h = tolower(line); lvl = match(h, /[^#]/) - 1
        if (sec && lvl <= seclvl) sec = 0
        if (lvl >= 2 && h ~ /supersed|dependenc/) { sec = 1; seclvl = lvl }
        stathead = (h ~ /^#+[ \t]+status[ \t]*$/)
        next
      }
      if (stathead) {
        if (line ~ /[^ \t]/) { if (!have) { print "status\t" status_word(norm(line)); have = 1 } stathead = 0 }
        next
      }
      n = norm(line)
      istable = (line ~ /^[ \t]*\|/)
      if (n ~ /^status:/) {
        if (!have) { v = n; sub(/^status:/, "", v); print "status\t" status_word(v); have = 1 }
      } else if (n ~ /^(superseded|amended|deprecated)-by:/) {
        k = n; sub(/-by:.*/, "", k); v = n; sub(/^[a-z]+-by:/, "", v)
        emit_nums(v, "ptr\t" k)
      } else if ((sec || istable) && n ~ /^(supersedes|amends):/) {
        k = (n ~ /^supersedes/) ? "superseded" : "amended"; v = n; sub(/^[a-z]+:/, "", v)
        emit_nums(v, "claim\t" k)
      }
    }
  ' "$1"
}

ADR_VOCAB=" proposed accepted rejected amended superseded deprecated "
declare -A adr_status=() adr_has_status=() ptr_set=() ptr_kind_count=()
declare -a claims=() links=()

if [[ $REQUIRE_STATUS -eq 1 || $REQUIRE_POINTER -eq 1 || $REQUIRE_BIDIR -eq 1 || $NO_DANGLING -eq 1 ]]; then
  for key in "${!num_to_files[@]}"; do
    [[ $key == "000" ]] && continue # template: carries the literal placeholder vocabulary
    while IFS= read -r base; do
      while IFS=$'\t' read -r rtype a b; do
        case "$rtype" in
        status)
          adr_has_status["$key"]=1
          adr_status["$key"]="$a"
          ;;
        claim) claims+=("$key:$a:$b") ;;
        ptr)
          ptr_set["$key:$a:$b"]=1
          ptr_kind_count["$key:$a"]=$((${ptr_kind_count["$key:$a"]:-0} + 1))
          ;;
        link) links+=("$key:$a") ;;
        esac
      done < <(parse_adr "$ADR_DIR/$base")
    done <<<"${num_to_files[$key]}"
  done

  # Findings of checks 1/2 are warnings unless --strict.
  soft_label="WARN"
  [[ $STRICT -eq 1 ]] && soft_label="ERROR"
  soft_count=0

  if [[ $REQUIRE_STATUS -eq 1 ]]; then
    for key in $(printf '%s\n' "${!num_to_files[@]}" | sort); do
      [[ $key == "000" ]] && continue
      if [[ -z ${adr_has_status[$key]:-} ]]; then
        echo "$soft_label: ADR $key has no Status line"
        soft_count=$((soft_count + 1))
      elif [[ $ADR_VOCAB != *" ${adr_status[$key]} "* || -z ${adr_status[$key]} ]]; then
        echo "$soft_label: ADR $key has status '${adr_status[$key]}', expected one of:$ADR_VOCAB"
        soft_count=$((soft_count + 1))
      fi
    done
  fi

  if [[ $REQUIRE_POINTER -eq 1 ]]; then
    for key in $(printf '%s\n' "${!adr_status[@]}" | sort); do
      st="${adr_status[$key]}"
      case "$st" in
      superseded | amended | deprecated)
        if [[ ${ptr_kind_count["$key:$st"]:-0} -eq 0 ]]; then
          echo "$soft_label: ADR $key is $st but has no *${st^}-by:* pointer to an ADR number"
          soft_count=$((soft_count + 1))
        fi
        ;;
      esac
    done
  fi

  if [[ $soft_count -gt 0 ]]; then
    echo ""
    if [[ $STRICT -eq 1 ]]; then
      errors=1
    else
      echo "(status/pointer findings are warnings; pass --strict to fail on them)"
      echo ""
    fi
  fi

  if [[ $REQUIRE_BIDIR -eq 1 ]]; then
    bidir_lines=()
    for c in "${claims[@]}"; do
      IFS=':' read -r from kind to <<<"$c"
      verb="supersedes"
      [[ $kind == amended ]] && verb="amends"
      if [[ -z ${num_to_files[$to]:-} ]]; then
        bidir_lines+=("  ADR $from $verb ADR $to, which does not exist")
      elif [[ ! -v ptr_set["$to:$kind:$from"] ]]; then
        bidir_lines+=("  ADR $from $verb ADR $to, but ADR $to has no *${kind^}-by:* pointer to ADR $from")
      fi
    done
    if [[ ${#bidir_lines[@]} -gt 0 ]]; then
      echo "ERROR: Supersession claims without a back-pointer in $ADR_DIR:"
      printf '%s\n' "${bidir_lines[@]}" | sort -u
      echo ""
      errors=1
    fi
  fi

  if [[ $NO_DANGLING -eq 1 ]]; then
    dangling_lines=()
    for l in "${links[@]}"; do
      from="${l%%:*}"
      target="${l#*:}"
      [[ -f "$ADR_DIR/$target" ]] || dangling_lines+=("  ADR $from links to missing $target")
    done
    if [[ ${#dangling_lines[@]} -gt 0 ]]; then
      echo "ERROR: Dangling ADR links in $ADR_DIR:"
      printf '%s\n' "${dangling_lines[@]}" | sort -u
      echo ""
      errors=1
    fi
  fi
fi

# ── result ───────────────────────────────────────────────────────────────────
if [[ $errors -eq 0 ]]; then
  count=${#num_to_files[@]}
  echo "adr-conflict-check: OK ($count ADR(s) in $ADR_DIR)"
  exit 0
else
  exit 1
fi
