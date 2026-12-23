#!/usr/bin/env bash
# Ждёт сборку последнего коммита и печатает итог каждого задания, а у сбойных — что именно не прошло. Нужен gh. С ключом vm — то же про виртуальные машины.
# Журналы целиком (gh run view --log-failed) открываются не из всякой сети, а эти строки приходят через API.
cd "$(dirname "$0")/.." || exit
api='repos/{owner}/{repo}'; sha=$(git rev-parse HEAD); file=${1:-build}.yml status='' tries=0
until [[ $status == completed ]]; do
    run=$(gh api "$api/actions/runs?head_sha=$sha" --jq "[.workflow_runs[] | select(.path | contains(\"/$file\"))][0] // empty | \"\\(.id) \\(.status) \\(.conclusion) \\(.html_url)\"") || exit
    read -r id status result url <<<"$run"
    (( id || ++tries < 8 )) || { echo "Сборки для $sha нет. Коммит отправлен на GitHub?"; exit 1; }
    [[ $status == completed ]] || sleep 15
done
gh api "$api/actions/runs/$id/jobs?per_page=100" --jq '.jobs[] | "\(.id)\t\(.conclusion)\t\(.name)"' | while IFS=$'\t' read -r job end name; do
    printf '%-10s %s\n' "$end" "$name"
    [[ $end == success || $end == skipped ]] || gh api "$api/check-runs/$job/annotations" --jq '.[] | "    " + .message' | cut -c1-1500
done
echo "Итог: $result, $url"
[[ $result == success ]]
