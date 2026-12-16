#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025 ru322

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="${THGIT_DIR:-$SCRIPT_DIR}"
BRANCH="${THGIT_BRANCH:-master}"
POST_DELAY="${THGIT_POST_DELAY:-2}"

log() {
  local ts
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  printf '[thgit] %s\n' "$1"
  printf '[%s] %s\n' "$ts" "$1" >>"$REPO_DIR/thgit.log" 2>/dev/null || true
}

usage() {
  cat <<'EOF'
Usage: thgit.sh [-d <dir>] [-b <branch>] <command> [args...]

Commands:
  init [remote_url]   Initialize Git repository, .gitignore, and .gitattributes
  pre                 Pull latest save data before launching a game (Lutris pre-launch)
  post                Commit and push updated save data after exiting (Lutris post-exit)
  run -- <cmd...>     Run pre, execute <cmd...>, then run post (Steam launch options / CLI)

Options:
  -d, --dir <dir>        Target parent directory of Touhou game folders (default: script directory or $THGIT_DIR)
  -b, --branch <branch>  Git branch name (default: master or $THGIT_BRANCH)
  -h, --help             Show this help message
EOF
}

require_git() {
  if ! command -v git >/dev/null 2>&1; then
    log "エラー: git が見つかりません。インストールしてから再実行してください"
    exit 1
  fi
}

has_origin() {
  git -C "$REPO_DIR" remote get-url origin >/dev/null 2>&1
}

is_remote_reachable() {
  has_origin && GIT_TERMINAL_PROMPT=0 git -C "$REPO_DIR" ls-remote origin >/dev/null 2>&1
}

remote_has_branch() {
  local out
  out="$(GIT_TERMINAL_PROMPT=0 git -C "$REPO_DIR" ls-remote --heads origin "$BRANCH" 2>/dev/null || true)"
  [[ -n "$out" ]]
}

backup_user_data() {
  local ts backup_dir dir name dst
  ts="$(date '+%Y%m%d_%H%M%S')"
  backup_dir="$REPO_DIR/_backup_$ts"
  mkdir -p "$backup_dir"
  log "バックアップ作成中: $backup_dir"

  shopt -s nullglob
  for dir in "$REPO_DIR"/*/; do
    name="$(basename -- "$dir")"
    [[ "$name" == _backup_* || "$name" == .git ]] && continue

    local scores=("$dir"scoreth*.dat "$dir"score[0-9]*.dat)
    [[ -f "$dir/score.dat" ]] && scores+=("$dir/score.dat")
    local cfgs=("$dir"*.cfg)
    if [[ ${#scores[@]} -eq 0 && ! -d "$dir/replay" && ! -d "$dir/bestshot" && ! -d "$dir/profile" && ${#cfgs[@]} -eq 0 ]]; then
      continue
    fi

    dst="$backup_dir/$name"
    mkdir -p "$dst"
    if [[ ${#scores[@]} -gt 0 ]]; then
      cp -f -- "${scores[@]}" "$dst/"
    fi
    [[ -d "$dir/replay" ]] && cp -a -- "$dir/replay" "$dst/"
    [[ -d "$dir/bestshot" ]] && cp -a -- "$dir/bestshot" "$dst/"
    [[ -d "$dir/profile" ]] && cp -a -- "$dir/profile" "$dst/"
    if [[ ${#cfgs[@]} -gt 0 ]]; then
      cp -f -- "${cfgs[@]}" "$dst/"
    fi
  done
  shopt -u nullglob

  log "バックアップ完了"
}

init_gitignore() {
  local path="$REPO_DIR/.gitignore"
  if [[ ! -f "$path" ]]; then
    cat >"$path" <<'EOF'
# 全てを無視
*

# ユーザーデータのみを追跡
!.gitignore
!.gitattributes

# 探索対象とするディレクトリ（バックアップフォルダは除外）
!*/
_backup_*/

# thgit.log は除外
thgit.log

# スコアデータ
# score.dat: 紅魔郷～花映塚 / 黄昏フロンティア作品の一部
# scoreth*.dat: 文花帖・風神録・地霊殿・星蓮船・th12.5以降・体験版
# score[0-9]*.dat: 非想天則 (score123.dat)
!*/score.dat
!*/scoreth*.dat
!*/score[0-9]*.dat

# リプレイ・ベストショット・プロファイル
!*/replay/
!*/replay/**
!*/bestshot/
!*/bestshot/**
!*/profile/
!*/profile/**

# 設定ファイル
!*/*.cfg
EOF
    log ".gitignoreを作成しました"
  fi
}

init_gitattributes() {
  local path="$REPO_DIR/.gitattributes"
  if [[ ! -f "$path" ]]; then
    cat >"$path" <<'EOF'
# 全てのファイルをバイナリとして扱う
* binary
EOF
    log ".gitattributesを作成しました"
  fi
}

cmd_init() {
  local remote_url="${1:-}"
  require_git
  mkdir -p "$REPO_DIR"
  log "=== セットアップを開始します ($REPO_DIR) ==="

  local is_new_repo=0
  if [[ ! -d "$REPO_DIR/.git" ]]; then
    log "Gitリポジトリを初期化中..."
    git -C "$REPO_DIR" init -b "$BRANCH" >/dev/null
    is_new_repo=1

    if [[ -z "$remote_url" && -t 0 ]]; then
      read -r -p "リモートリポジトリのURLを入力してください: " remote_url
    fi
    if [[ -n "$remote_url" ]]; then
      git -C "$REPO_DIR" remote add origin "$remote_url"
      log "リモートリポジトリを登録しました: $remote_url"
    fi
  else
    log "既存のGitリポジトリを使用します"
    if [[ -n "$remote_url" ]] && ! has_origin; then
      git -C "$REPO_DIR" remote add origin "$remote_url"
      log "リモートリポジトリを登録しました: $remote_url"
    fi
  fi

  if is_remote_reachable; then
    log "リモートデータを確認中..."
    GIT_TERMINAL_PROMPT=0 git -C "$REPO_DIR" fetch origin >/dev/null 2>&1 || true

    if remote_has_branch; then
      log "リモートにデータが存在します"
      if [[ "$is_new_repo" -eq 1 ]]; then
        if ! git -C "$REPO_DIR" checkout -b "$BRANCH" "origin/$BRANCH" >/dev/null 2>&1; then
          log "ローカルファイルとリモートデータの衝突を検出しました"
          local choice="R"
          if [[ -t 0 ]]; then
            read -r -p "どちらを優先しますか？ (R: リモート / L: ローカル) [R]: " choice
          fi
          if [[ "$choice" == "L" || "$choice" == "l" ]]; then
            init_gitignore
            init_gitattributes
            git -C "$REPO_DIR" add -A
            git -C "$REPO_DIR" commit -m "Initial local data" >/dev/null || true
            git -C "$REPO_DIR" branch -M "$BRANCH"
            git -C "$REPO_DIR" pull --no-rebase origin "$BRANCH" --allow-unrelated-histories -X ours >/dev/null 2>&1 || true
            log "ローカルのデータを維持してマージしました"
          else
            backup_user_data
            git -C "$REPO_DIR" checkout -f -B "$BRANCH" "origin/$BRANCH" >/dev/null
            log "リモートのデータで上書きしました"
          fi
        else
          log "リモートデータを取得しました"
        fi
      else
        if ! GIT_TERMINAL_PROMPT=0 git -C "$REPO_DIR" pull --no-rebase origin "$BRANCH" >/dev/null 2>&1; then
          log "Pull時にエラーが発生したため、リモート優先で解決します"
          backup_user_data
          GIT_TERMINAL_PROMPT=0 git -C "$REPO_DIR" fetch origin >/dev/null 2>&1 || true
          git -C "$REPO_DIR" reset --hard "origin/$BRANCH" >/dev/null
          log "リモートのデータで上書きしました"
        else
          log "同期完了"
        fi
      fi
    else
      log "リモートにデータがありません（新規リポジトリ）"
      git -C "$REPO_DIR" checkout -B "$BRANCH" >/dev/null 2>&1 || true
    fi
  else
    log "オフラインまたはリモート未設定のため、初回同期をスキップします"
    git -C "$REPO_DIR" checkout -B "$BRANCH" >/dev/null 2>&1 || true
  fi

  init_gitignore
  init_gitattributes
  printf 'setup-complete\n' >"$REPO_DIR/.thgit-setup"
  log "=== セットアップ完了 ==="
}

cmd_pre() {
  require_git
  if [[ ! -d "$REPO_DIR/.git" ]]; then
    log "エラー: Gitリポジトリが見つかりません。先に 'thgit.sh init' を実行してください"
    return 0
  fi

  if ! is_remote_reachable; then
    log "オフラインまたはリモート未設定のため、同期をスキップします"
    return 0
  fi

  if ! remote_has_branch; then
    log "リモートにブランチ '$BRANCH' がまだ存在しないため、Pullをスキップします"
    return 0
  fi

  log "同期中..."
  local pull_output
  if pull_output="$(GIT_TERMINAL_PROMPT=0 git -C "$REPO_DIR" pull --no-rebase origin "$BRANCH" 2>&1)"; then
    log "同期完了"
    return 0
  fi

  local status
  status="$(git -C "$REPO_DIR" status --porcelain)"
  if printf '%s\n' "$status" | grep -Eq '^(UU|AA|DD)'; then
    log "コンフリクトが発生しました。リモート優先で解決します..."
    backup_user_data
    GIT_TERMINAL_PROMPT=0 git -C "$REPO_DIR" fetch origin >/dev/null 2>&1 || true
    git -C "$REPO_DIR" reset --hard "origin/$BRANCH" >/dev/null
    log "リモートのデータで上書きしました"
    return 0
  fi

  log "Pull時にエラーが発生しました: $pull_output"
  return 0
}

cmd_post() {
  require_git
  if [[ ! -d "$REPO_DIR/.git" ]]; then
    log "エラー: Gitリポジトリが見つかりません。先に 'thgit.sh init' を実行してください"
    return 0
  fi

  if [[ "$POST_DELAY" != "0" ]]; then
    log "データ保存待機中..."
    sleep "$POST_DELAY"
  fi

  local status
  status="$(git -C "$REPO_DIR" status --porcelain)"
  if [[ -z "$status" ]]; then
    log "変更はありません"
    return 0
  fi

  log "変更を検出しました"

  local attempt=0
  local add_ok=0
  local add_output=""
  while [[ "$attempt" -lt 3 ]]; do
    attempt=$((attempt + 1))
    if add_output="$(git -C "$REPO_DIR" add -A 2>&1)"; then
      add_ok=1
      break
    fi
    log "git add 失敗 (試行 $attempt/3): $add_output"
    [[ "$attempt" -lt 3 ]] && sleep 2
  done

  if [[ "$add_ok" -ne 1 ]]; then
    log "エラー: ファイルのステージングに失敗しました"
    return 0
  fi

  if [[ -z "$(git -C "$REPO_DIR" diff --cached --name-only)" ]]; then
    log "ステージされた変更がありません"
    return 0
  fi

  local host commit_msg
  host="$(hostname 2>/dev/null || uname -n)"
  commit_msg="AutoSave: $(date '+%Y/%m/%d %H:%M:%S') @ $host"
  git -C "$REPO_DIR" commit -m "$commit_msg" >/dev/null
  log "コミット完了: $commit_msg"

  if ! is_remote_reachable; then
    log "オフラインまたはリモート未設定のため、Pushは次回に持ち越します"
    return 0
  fi

  log "アップロード中..."
  local push_output
  if push_output="$(GIT_TERMINAL_PROMPT=0 git -C "$REPO_DIR" push origin "$BRANCH" 2>&1)"; then
    log "アップロード完了"
  else
    log "エラー: プッシュに失敗しました: $push_output"
    log "手動で 'git -C \"$REPO_DIR\" push origin $BRANCH' を実行してください"
  fi
}

cmd_run() {
  if [[ "${1:-}" == "--" ]]; then
    shift
  fi
  if [[ $# -eq 0 ]]; then
    log "エラー: 実行するコマンドを指定してください (例: thgit.sh run -- <command...>)"
    exit 1
  fi

  cmd_pre
  set +e
  "$@"
  local game_rc=$?
  set -e
  cmd_post
  return "$game_rc"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--dir)
      [[ $# -ge 2 ]] || { usage >&2; exit 1; }
      REPO_DIR="$2"
      shift 2
      ;;
    -b|--branch)
      [[ $# -ge 2 ]] || { usage >&2; exit 1; }
      BRANCH="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      printf 'Unknown option: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
    *)
      break
      ;;
  esac
done

subcommand="${1:-}"
shift || true

case "$subcommand" in
  init) cmd_init "$@" ;;
  pre) cmd_pre "$@" ;;
  post) cmd_post "$@" ;;
  run) cmd_run "$@" ;;
  "")
    usage >&2
    exit 1
    ;;
  *)
    printf 'Unknown command: %s\n' "$subcommand" >&2
    usage >&2
    exit 1
    ;;
esac
