#!/usr/bin/env bash
# Content keys and output manifests shared by native and cross build stages.
# GNU coreutils are installed on every build host, including macos-setup.sh.
# Use one Python process per key when available, otherwise GNU coreutils.
_build_cache_py() {
  python3 -S - "$@" <<'PY'
import hashlib
import os
import stat as stmod
import sys

EXCLUDED = {".git", ".hg", ".svn", ".env"}

def is_excluded_path(p):
    for part in p.split("/"):
        if part in EXCLUDED or part.endswith(".env"):
            return True
    return False

mode = sys.argv[1]
identity = sys.argv[2]
inputs = sys.argv[3:]
strict = mode == "manifest"

def walk_deref(root, seen_paths, ancestors, parent=None):
    # Follow symlinks like `find -L`, detecting directory cycles and excluding
    # .git/.hg/.svn/.env/*.env without ever opening excluded files.
    if root in seen_paths:
        return
    try:
        lst = os.lstat(root)
    except FileNotFoundError:
        sys.stderr.write(f"Missing cache input: {root}\n")
        sys.exit(1)
    except OSError as e:
        sys.stderr.write(f"Cannot inspect cache input {root}: {e}\n")
        sys.exit(1)

    try:
        link = stmod.S_ISLNK(lst.st_mode)
        st = os.stat(root) if link else lst
    except FileNotFoundError:
        if strict:
            sys.stderr.write(f"Missing cache output: {root}\n")
            sys.exit(1)
        st = None
    except OSError as e:
        sys.stderr.write(f"Cannot inspect cache input {root}: {e}\n")
        sys.exit(1)

    if parent is None or link:
        real = os.path.realpath(root)
        if is_excluded_path(real):
            if strict:
                sys.stderr.write(f"Excluded node in cache outputs: {root}\n")
                sys.exit(1)
            return
    else:
        real = os.path.join(parent, os.path.basename(root))

    if st is not None and stmod.S_ISDIR(st.st_mode):
        dev_ino = (st.st_dev, st.st_ino)
        if dev_ino in ancestors:
            sys.stderr.write(f"Directory symlink cycle: {root}\n")
            sys.exit(1)
        seen_paths[root] = (lst, st, real)
        ancestors.add(dev_ino)
        try:
            with os.scandir(root) as it:
                entries = list(it)
        except OSError as e:
            sys.stderr.write(f"Cannot scan directory {root}: {e}\n")
            sys.exit(1)
        for entry in entries:
            name = entry.name
            child = root.rstrip("/") + "/" + name if root != "/" else "/" + name
            if name in EXCLUDED or name.endswith(".env"):
                if strict:
                    sys.stderr.write(f"Excluded node in cache outputs: {child}\n")
                    sys.exit(1)
                continue
            walk_deref(child, seen_paths, ancestors, real)
        ancestors.remove(dev_ino)
    else:
        seen_paths[root] = (lst, st, real)

def hash_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1 << 20)
            if not chunk:
                break
            h.update(chunk)
    return h.digest()

seen = {}
for p in inputs:
    if is_excluded_path(p):
        if strict:
            sys.stderr.write(f"Excluded node in cache outputs: {p}\n")
            sys.exit(1)
        continue
    walk_deref(p, seen, set())

items = sorted(seen.keys())
out = hashlib.sha256()
out.update(b"wn-cache-v4\0")
out.update(identity.encode("utf-8", "surrogateescape"))
out.update(b"\0")
for p in items:
    lst, st, real = seen[p]
    pb = p.encode("utf-8", "surrogateescape")
    rb = real.encode("utf-8", "surrogateescape")
    out.update(pb)
    out.update(b"\0")
    out.update(rb)
    out.update(b"\0")
    out.update(f"{lst.st_mode:x}".encode("ascii"))
    out.update(b"\0")
    if stmod.S_ISLNK(lst.st_mode):
        out.update(os.readlink(p).encode("utf-8", "surrogateescape"))
    out.update(b"\0")
    if st is not None:
        out.update(f"{st.st_mode:x}".encode("ascii"))
        out.update(b"\0")
        if stmod.S_ISREG(st.st_mode):
            out.update(hash_file(p))
        elif not stmod.S_ISDIR(st.st_mode):
            sys.exit(f"Unsupported cache input: {p}")
    out.update(b"\0")
print(out.hexdigest())
PY
}
build_cache_key() (
  set -o pipefail
  local identity="$1" path real item dir hash=sha256sum sort=sort stat=stat resolve=realpath
  shift
  if command -v python3 >/dev/null 2>&1; then
    _build_cache_py key "$identity" "$@"
    return
  fi
  command -v gsha256sum >/dev/null 2>&1 && hash=gsha256sum
  command -v gsort >/dev/null 2>&1 && sort=gsort
  command -v gstat >/dev/null 2>&1 && stat=gstat
  command -v grealpath >/dev/null 2>&1 && resolve=grealpath
  dir="$(mktemp -d)" || return
  trap 'rm -rf "$dir"' EXIT
  : >"$dir/paths"
  for path in "$@"; do
    case "/$path/" in */.git/* | */.hg/* | */.svn/* | */.env/* | *.env/*) continue ;; esac
    if [ ! -e "$path" ] && [ ! -L "$path" ]; then
      echo "Missing cache input: $path" >&2
      return 1
    fi
    # find reports directory symlink cycles as errors, never partial keys.
    find -L "$path" \( -name .git -o -name .hg -o -name .svn -o -name .env -o -name '*.env' \) -prune -o -print0 >>"$dir/paths" || return
  done
  LC_ALL=C "$sort" -zu "$dir/paths" >"$dir/sorted" || return
  # Resolve names even when SDK symlink targets are absent. The walk rejects
  # directory cycles, and the checks below still require every node to exist.
  # Resolve in batches rather than launching one process per SDK header.
  : >"$dir/resolved"
  if [ -s "$dir/sorted" ]; then
    xargs -0 "$resolve" -m -z -- <"$dir/sorted" >"$dir/resolved" || return
  fi
  # Stream complete path pairs. Keep the four output lists open across headers.
  while IFS= read -r -d '' item; do
    IFS= read -r -d '' -u 7 real || return 1
    case "/$real/" in */.git/* | */.hg/* | */.svn/* | */.env/* | *.env/*) continue ;; esac
    printf '%s\0' "$item" >&3 || return
    printf '%s\0%s\0' "$item" "$real" >&6 || return
    if [ -f "$item" ]; then
      printf '%s\0' "$item" >&5 || return
    elif [ ! -d "$item" ]; then
      if [ -L "$item" ] && [ ! -e "$item" ]; then continue; fi
      echo "Unsupported cache input: $item" >&2
      return 1
    fi
    printf '%s\0' "$item" >&4 || return
  done <"$dir/sorted" 7<"$dir/resolved" 3>"$dir/safe" 4>"$dir/targets" 5>"$dir/files" 6>"$dir/names" || return
  # Names, target names, modes and contents matter; mtimes/ownership do not.
  # No .env is ever opened, including an innocently named link to one.
  {
    printf 'wn-cache-v3\0%s\0' "$identity"
    if [ -s "$dir/targets" ]; then
      xargs -0 "$stat" -L --printf='%n\000%f\000' -- <"$dir/targets" || exit 1
    fi
    if [ -s "$dir/safe" ]; then
      # Non-dereferenced %N includes raw link text (relative vs absolute).
      LC_ALL=C QUOTING_STYLE=shell-escape-always xargs -0 "$stat" --printf='%n\000%f\000%N\000' -- <"$dir/safe" || exit 1
      cat "$dir/names" || exit 1
    fi
    if [ -s "$dir/files" ]; then
      xargs -0 "$hash" --zero -- <"$dir/files" || exit 1
    fi
  } | "$hash" | cut -d' ' -f1
)
build_cache_manifest() (
  local dir path item real resolve=realpath
  if command -v python3 >/dev/null 2>&1; then
    for path in "$@"; do
      [ -e "$path" ] || return 1
    done
    _build_cache_py manifest outputs "$@"
    return
  fi
  command -v grealpath >/dev/null 2>&1 && resolve=grealpath
  dir="$(mktemp -d)" || return
  trap 'rm -rf "$dir"' EXIT
  : >"$dir/paths"
  for path in "$@"; do
    [ -e "$path" ] || return 1
    # Outputs cannot silently omit secrets that an archiver would include.
    # This walk and canonicalization inspect names only, never file bytes.
    find -L "$path" -print0 >>"$dir/paths" || return
  done
  : >"$dir/resolved"
  if [ -s "$dir/paths" ]; then
    xargs -0 "$resolve" -e -z -- <"$dir/paths" >"$dir/resolved" || return
  fi
  while IFS= read -r -d '' item && IFS= read -r -d '' real <&3; do
    case "/$item/ /$real/" in
    */.git/* | */.hg/* | */.svn/* | */.env/* | *.env/*)
      echo "Excluded node in cache outputs: $item" >&2
      return 1
      ;;
    esac
  done <"$dir/paths" 3<"$dir/resolved"
  build_cache_key outputs "$@"
)
build_cache_fresh() {
  local key="$1" stamp="$2" manifest saved
  shift 2
  [ -f "$stamp" ] && [ "$#" -gt 0 ] || return 1
  IFS= read -r saved <"$stamp" || return 1
  [ "$saved" = "$key" ] || return 1
  manifest="$(build_cache_manifest "$@")" || return 1
  [ "$(cat "$stamp")" = "$(printf '%s\n%s' "$key" "$manifest")" ]
}
build_cache_store() {
  local key="$1" stamp="$2" manifest tmp
  shift 2
  [ "$#" -gt 0 ] || return 1
  manifest="$(build_cache_manifest "$@")" || return
  mkdir -p "$(dirname "$stamp")" || return
  tmp="$(mktemp "$stamp.XXXXXX")" || return
  if ! printf '%s\n%s\n' "$key" "$manifest" >"$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  mv -f "$tmp" "$stamp"
}
# Relocatable content-hash stamps for prebuilt dependency packs shared across
# different checkout paths (/work, Flatpak /run/build/..., ngit worktrees).
prebuilt_hash() (
  set -o pipefail
  local root="$1" identity="$2" hash=sha256sum sort=sort p f
  shift 2
  command -v gsha256sum >/dev/null 2>&1 && hash=gsha256sum
  command -v gsort >/dev/null 2>&1 && sort=gsort
  cd "$root" || return 1
  {
    printf 'wn-prebuilt-v1\0%s\0' "$identity"
    for p in "$@"; do
      if [ -d "$p" ]; then
        find "$p" \( -name .git -o -name target \) -prune -o -type f -print | LC_ALL=C "$sort" | while IFS= read -r f; do
          printf '%s\0' "$f"
          "$hash" "$f" | awk '{print $1}'
        done
      elif [ -f "$p" ]; then
        printf '%s\0' "$p"
        "$hash" "$p" | awk '{print $1}'
      else
        echo "Missing prebuilt file: $p" >&2
        exit 1
      fi
    done
  } | "$hash" | cut -d' ' -f1
)
prebuilt_stamp_fresh() {
  local root="$1" key="$2" stamp="$3" manifest saved
  shift 3
  [ -f "$stamp" ] && [ "$#" -gt 0 ] || return 1
  IFS= read -r saved <"$stamp" || return 1
  [ "$saved" = "$key" ] || return 1
  manifest="$(prebuilt_hash "$root" outputs "$@")" || return 1
  [ "$(cat "$stamp")" = "$(printf '%s\n%s' "$key" "$manifest")" ]
}
prebuilt_stamp_store() {
  local root="$1" key="$2" stamp="$3" manifest tmp
  shift 3
  [ "$#" -gt 0 ] || return 1
  manifest="$(prebuilt_hash "$root" outputs "$@")" || return 1
  mkdir -p "$(dirname "$stamp")" || return 1
  tmp="$(mktemp "$stamp.XXXXXX")" || return 1
  if ! printf '%s\n%s\n' "$key" "$manifest" >"$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  mv -f "$tmp" "$stamp"
}
