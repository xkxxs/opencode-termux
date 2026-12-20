#!/data/data/com.termux/files/usr/bin/bash
# opencode-shared — 强制共享服务模式 (不注入 --standalone)
export OPENCODE_STANDALONE=0
exec "$(dirname "$0")/opencode" "$@"
