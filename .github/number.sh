#!/usr/bin/env bash
# Печатает номер следующей сборки, с ключом --notes — её описание из CHANGELOG.md. Не описана — ошибка.
# Если с одной из прошлых сборок изменились только документы, новой сборки не будет: номера нет.
# Его зовёт build.yml. Перед отправкой кода запускайте сами.
cd "$(dirname "$0")/.." || exit
git fetch -q --tags origin; last=0
for t in $(git tag -l 'build-*'); do
    git diff --quiet "$t" -- . ':!*.md' ':!docs' && { echo "Программа та же, что в $t: новой сборки не будет." >&2; exit 0; }
    (( ${t#build-} > last )) && last=${t#build-}
done
notes=$(awk -v n=$(( last + 1 )) '{ sub(/\r$/, "") } /^## / { on = $3 == n; next } on' CHANGELOG.md)
[[ $notes =~ [^[:space:]] ]] || { echo "${GITHUB_ACTIONS:+::error::}Опишите изменения в CHANGELOG.md, в разделе «## Сборка $(( last + 1 ))»." >&2; exit 1; }
if [[ ${1-} == --notes ]]; then printf '%s\n' "$notes" | sed '/./,$!d'; else echo $(( last + 1 )); fi
