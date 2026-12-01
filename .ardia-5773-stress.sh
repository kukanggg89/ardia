#!/usr/bin/env bash
set -euo pipefail
log_dir="$(mktemp -d)"
if ! sudo apt-get update -qq >"$log_dir/apt.log" 2>&1 ||
   ! sudo apt-get install -y -qq --no-install-recommends pkg-config xvfb xauth libfontconfig-dev libfreetype-dev libwayland-dev libxkbcommon-dev libxkbcommon-x11-dev libx11-dev libx11-xcb-dev libxcb1-dev libvulkan1 mesa-vulkan-drivers libasound2-dev libssl-dev >>"$log_dir/apt.log" 2>&1; then
  tail -20 "$log_dir/apt.log"
  exit 1
fi
if ! cargo test --locked -p ardia-app --lib --test strip_follow --no-run --message-format=json >"$log_dir/build.json" 2>"$log_dir/build.log"; then
  tail -22 "$log_dir/build.log"
  tail -100 "$log_dir/build.json" | python3 -c 'import json,sys; [print(m["message"]["rendered"]) for l in sys.stdin if (m := json.loads(l)).get("reason") == "compiler-message" and m["message"].get("level") == "error"]'
  exit 1
fi
mapfile -t bins < <(python3 - "$log_dir/build.json" <<'PY'
import json, sys
artifacts = [json.loads(line) for line in open(sys.argv[1])]
for name in ["ardia_app", "strip_follow"]:
    print(next(m["executable"] for m in artifacts if m.get("executable") and m["target"]["name"] == name and m["profile"]["test"]))
PY
)
run_round() {
  local round="$1" lib_status=0 strip_status=0
  "${bins[0]}" --test-threads=8 --skip race_lab:: >"$log_dir/lib-$round.log" 2>&1 || lib_status=$?
  "${bins[1]}" --test-threads=8 >"$log_dir/strip-$round.log" 2>&1 || strip_status=$?
  printf '%s %s\n' "$lib_status" "$strip_status" >"$log_dir/$round.status"
}
for round in $(seq 1 20); do
  run_round "$round" &
  if (( round % 4 == 0 )); then wait; fi
done
failed=0
for round in $(seq 1 20); do
  read -r lib_status strip_status <"$log_dir/$round.status"
  if (( lib_status || strip_status )); then
    failed=$((failed+1))
    printf 'Round %s failed\n' "$round"
    awk '/FAILED|panicked|Err.*Busy/ { print }' "$log_dir/lib-$round.log" "$log_dir/strip-$round.log"
  fi
done
printf '%s/20 failed\n' "$failed"
test "$failed" -eq 0
