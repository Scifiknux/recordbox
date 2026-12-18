"""Publish a verified diagnostic to the explicitly disposable USB, preserving its current roots.
Usage: python3 publish_az_diagnostics.py LOCAL_CANDIDATE POST_HARDWARE_SNAPSHOT UNIQUE_SUFFIX
Hard-bound to the known disposable volume UUID. Does not format, erase, or touch other drives.
"""
from pathlib import Path
import hashlib,json,plistlib,shutil,subprocess,sys
candidate,snapshot=map(lambda s:Path(s).resolve(),sys.argv[1:3]);suffix=sys.argv[3]
assert suffix.isalnum() or all(c.isalnum() or c=='-' for c in suffix)
assert not str(candidate).startswith('/Volumes/') and not str(snapshot).startswith('/Volumes/')
root=Path('/Volumes/5859028099')
info=plistlib.loads(subprocess.check_output(['diskutil','info','-plist',str(root)]))
assert info['VolumeUUID']=='B26CAEEC-A217-3C82-8382-C6D64B95885F'
manifest=json.loads((candidate/'Recordbox-Experimental-Export.json').read_text())
assert manifest['state']=='hardware-crash-diagnostic-unverified'
def verify(directory,entries):
 for entry in entries:
  relative=Path(entry['path']);assert not relative.is_absolute() and '..' not in relative.parts
  p=directory/relative;assert not p.is_symlink() and p.is_file()
  assert p.stat().st_size==entry['bytes'] and hashlib.sha256(p.read_bytes()).hexdigest()==entry['sha256'],str(p)
verify(candidate,manifest['files'])
old=json.loads((snapshot/'snapshot-hashes.json').read_text());verify(snapshot,old);verify(root,old)
assert (root/'Recordbox-Experimental-Export.json').read_bytes()==(snapshot/'Recordbox-Experimental-Export.json').read_bytes()
next_dir=root/('.recordbox-next-'+suffix);backup=root/('.recordbox-before-'+suffix)
assert not next_dir.exists() and not backup.exists();next_dir.mkdir()
for name in ['Contents','PIONEER']:shutil.copytree(candidate/name,next_dir/name)
shutil.copy2(candidate/'Recordbox-Experimental-Export.json',next_dir/'Recordbox-Experimental-Export.json')
verify(next_dir,manifest['files']);backup.mkdir()
record={'volumeUUID':info['VolumeUUID'],'candidate':str(candidate),'backup':str(backup),'completed':[]}
journal=snapshot/('publication-'+suffix+'.json')
def checkpoint(step):
 record['completed'].append(step);journal.write_text(json.dumps(record,indent=2))
checkpoint('new payload verified; current roots match preserved snapshot')
for name in ['PIONEER','Contents','Recordbox-Experimental-Export.json']:
 (root/name).rename(backup/name);checkpoint('saved '+name)
for name in ['Contents','PIONEER','Recordbox-Experimental-Export.json']:
 (next_dir/name).rename(root/name);checkpoint('published '+name)
verify(root,manifest['files']);next_dir.rmdir();checkpoint('destination fully verified')
print('Published diagnostic:',manifest['tracks'],'tracks;',len(manifest['files']),'verified payload files; prior roots retained in',backup)
