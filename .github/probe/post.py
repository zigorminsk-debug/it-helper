import base64, json, os, pathlib, subprocess
work, system = pathlib.Path(os.environ['VM_DIR']) / 'files', os.environ['SYSTEM']
def post(name, text):
    body = dict(name=name, head_sha=os.environ['GITHUB_SHA'], status='completed', conclusion='neutral', output=dict(title=name, summary='проба', text=text))
    subprocess.run(['gh', 'api', f"repos/{os.environ['GITHUB_REPOSITORY']}/check-runs", '--input', '-', '--jq', '.id'], input=json.dumps(body).encode(), check=False)
keep = ('boot', 'stuck', 'desktop', 'timeout', 'shutdown', 'end', 'error', '1-start', '3-result', '9-weak', '13-print', '19-updates', '20-offer', '21-portals')
for d in sorted(work.iterdir()):
    log = d / 'log.txt'
    if log.exists():
        t = log.read_text(encoding='utf-8')
        for i in range(0, len(t), 30000): post(f'log-{system}-{d.name}-{i // 30000 + 1}', t[i:i + 30000])
    for f in sorted(d.glob('*.png')):
        if f.stem not in keep: continue
        b = base64.b64encode(f.read_bytes()).decode(); n = -(-len(b) // 65000)
        for i in range(n): post(f'img-{system}-{d.name}-{f.stem}-{i + 1}of{n}', b[i * 65000:(i + 1) * 65000])
