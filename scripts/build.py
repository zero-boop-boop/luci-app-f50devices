"""Build an architecture-independent, reproducible LuCI installation bundle."""
import hashlib
import io
import json
import pathlib
import tarfile

BASE = pathlib.Path(__file__).resolve().parent.parent
OUT = BASE / 'dist'
OUT.mkdir(exist_ok=True)
files = {}
for p in sorted((BASE / 'root').rglob('*')):
    if p.is_file():
        files['root/' + p.relative_to(BASE / 'root').as_posix()] = p.read_bytes()
for name in ['install.sh', 'uninstall.sh', 'rollback.sh']:
    files[name] = (BASE / 'scripts' / name).read_bytes()
files['LICENSE'] = (BASE / 'LICENSE').read_bytes()
manifest = {p[5:]: hashlib.sha256(b).hexdigest() for p, b in files.items() if p.startswith('root/')}
files['manifest.json'] = (json.dumps(manifest, indent=2) + '\n').encode()
files['manifest.txt'] = ''.join(p + '\n' for p in manifest).encode()
files['SHA256SUMS'] = ''.join(hashlib.sha256(b).hexdigest() + '  ' + p + '\n' for p, b in files.items()).encode()
def executable(name):
    return name.endswith('.sh') or '/etc/init.d/' in name or '/usr/libexec/' in name
dest = OUT / 'f50-device-manager-0.2.1.tar.gz'
# Fix gzip and tar metadata so identical source yields identical SHA256.
import gzip
with dest.open('wb') as raw, gzip.GzipFile(filename='', fileobj=raw, mode='wb', mtime=0) as gz, tarfile.open(fileobj=gz, mode='w') as tar:
    for name, data in sorted(files.items()):
        info = tarfile.TarInfo(name)
        info.size = len(data)
        info.mode = 0o755 if executable(name) else 0o644
        info.uid = info.gid = info.mtime = 0
        tar.addfile(info, io.BytesIO(data))
checksum = hashlib.sha256(dest.read_bytes()).hexdigest()
dest.with_suffix(dest.suffix + '.sha256').write_bytes((checksum + '  ' + dest.name + '\n').encode('ascii'))
print(json.dumps({'artifact': str(dest), 'bytes': dest.stat().st_size, 'sha256': checksum, 'installed_files': len(manifest)}, ensure_ascii=False))
