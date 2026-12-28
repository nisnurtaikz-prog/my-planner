#!/bin/sh
# Обновляет папку публичного репозитория из HEAD: без research/ (чужие материалы) и рабочих заметок.
# Использование: sh tool/publish_public.sh <папка клона>. Коммит и push — руками, после просмотра diff.
set -e
[ -d "$1/.git" ] || { echo "нет git-репозитория: $1" >&2; exit 1; }
git -C "$1" rm -rq --ignore-unmatch .
git archive HEAD -- . ':(exclude)research' ':(exclude)PROGRESS.md' ':(exclude)SPEC.md' ':(exclude)DESIGN_SYSTEM.md' \
  ':(exclude)FEATURE_MATRIX.md' ':(exclude)GLOSSARY.md' ':(exclude)CLAUDE.md' ':(exclude)docs/agents' ':(exclude).vscode' | tar -x -C "$1"
git -C "$1" add -A
git -C "$1" status --short
