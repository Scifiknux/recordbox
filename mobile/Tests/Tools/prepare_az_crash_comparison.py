"""Build a local A/B diagnostic from preserved USB snapshots; never writes a USB.
Usage: python3 prepare_az_crash_comparison.py SNAPSHOT_DIRECTORY NEW_OUTPUT
Requires decoded catalog.sqlite in each snapshot and /tmp/rb-encode-diagnostics.
Diagnostic, not a general-purpose exporter. No copyrighted media is bundled.
"""
import hashlib
import json
from pathlib import Path
import shutil
import sqlite3
import struct
import subprocess
import sys

base, output = map(lambda s: Path(s).resolve(), sys.argv[1:])
assert not str(output).startswith('/Volumes/'), 'Output must be local'
assert not output.exists(), 'Refusing to replace an existing candidate'
app, reference = base/'5859028099', base/'NEVERMORE'
output.mkdir(parents=True)
(output/'PIONEER/rekordbox').mkdir(parents=True)
(output/'Contents').mkdir()
plain = output/'diagnostic-catalog.sqlite'
shutil.copy2(app/'catalog.sqlite', plain)
db = sqlite3.connect(plain)
db.row_factory = sqlite3.Row
ref = sqlite3.connect(reference/'catalog.sqlite')
ref.row_factory = sqlite3.Row
rows = [dict(r) for r in db.execute('select * from content order by content_id limit 3')]
assert len(rows) == 3 and all(r['fileType'] == 4 for r in rows), 'This comparison targets the reported AAC export'
for table in ['content', 'playlist', 'playlist_content', 'cue', 'history', 'history_content']:
    db.execute('delete from '+table)

def sections(data):
    assert data[:4] == b'PMAI'
    h, n = struct.unpack_from('>II', data, 4)
    assert n == len(data)
    pos, result = h, []
    while pos < n:
        header, size = struct.unpack_from('>II', data, pos+4)
        assert 12 <= header <= size and pos+size <= n
        result.append(bytearray(data[pos:pos+size]))
        pos += size
    assert pos == n
    return result

def container(source, parts):
    out = bytearray(source[:28])+b''.join(parts)
    struct.pack_into('>I', out, 8, len(out))
    return out

def path_tag(path):
    body = (path+'\0').encode('utf-16-be')
    return bytearray(b'PPTH'+struct.pack('>III',16,16+len(body),len(body))+body)

def analysis_path(path):
    value = 0
    for i in struct.unpack('>'+'H'*(len(path.encode('utf-16-be'))//2),path.encode('utf-16-be')):
        value = (((value*0x5bc9+i)&0xffffffff)*0x93b5+i)&0xffffffff
    value %= 200003
    folder=(value&1)|((value>>1)&2)|((value>>4)&12)|((value>>5)&16)|((value>>8)&32)|((value>>10)&64)
    return f'/PIONEER/USBANLZ/P{folder:03X}/{value:08X}/ANLZ0000.DAT'

variants = [
    ('01 Reference analysis', 'reference', False, False),
    ('02 Corrected generated analysis', 'corrected', False, False),
    ('03 Reference analysis and metadata', 'reference', True, False),
    ('04 Corrected - hotcue autoload off', 'corrected', False, True),
]
report = []
paths = set()
for variant, (name, mode, metadata, no_autoload) in enumerate(variants, 1):
    db.execute('insert into playlist values(?,?,?,NULL,0,0)', (variant,variant-1,name))
    for index, original in enumerate(rows, 1):
        matched = dict(ref.execute('select * from content where title=?',(original['title'],)).fetchone())
        source_audio = app/original['path'].lstrip('/')
        reference_audio = Path('/Volumes/NEVERMORE')/matched['path'].lstrip('/')
        digest = hashlib.sha256(source_audio.read_bytes()).hexdigest()
        assert digest == hashlib.sha256(reference_audio.read_bytes()).hexdigest(), 'Audio differs between sources'
        row = original.copy()
        if metadata:
            row.update(matched)
            # These IDs refer to this app catalog's existing name/artwork tables.
            for key in row:
                if key.startswith('artist_id') or key in ['album_id','genre_id','label_id','key_id','color_id','image_id']:
                    row[key] = original[key]
        identity = (variant-1)*3+index
        audio_path = f'/Contents/diagnostic-{identity:02}.m4a'
        anlz_path = analysis_path(audio_path)
        assert anlz_path not in paths
        paths.add(anlz_path)
        row.update(content_id=identity,path=audio_path,fileName=Path(audio_path).name,analysisDataFilePath=anlz_path)
        if not metadata:
            row['masterContentId'] = identity
        if no_autoload:
            row['isHotCueAutoLoadOn'] = 0
        db.execute('insert into content('+','.join(row)+') values('+','.join('?'*len(row))+')',list(row.values()))
        db.execute('insert into playlist_content values(?,?,?)',(variant,identity,index))
        shutil.copy2(source_audio,output/audio_path.lstrip('/'))
        source_root, source_row = (reference,matched) if mode=='reference' else (app,original)
        for suffix in ['.DAT','.EXT','.2EX']:
            source = (source_root/source_row['analysisDataFilePath'].lstrip('/')).with_suffix(suffix).read_bytes()
            parts = sections(source)
            for i, part in enumerate(parts):
                tag = part[:4]
                if tag == b'PPTH':
                    parts[i] = path_tag(audio_path)
                elif mode=='corrected' and tag==b'PVBR':
                    assert not any(part[16:1616]), 'Unexpected seek offsets in AAC source'
                    struct.pack_into('>I',part,1616,0)
                elif mode=='corrected' and tag==b'PQT2':
                    struct.pack_into('>I',part,48,0)
                elif mode=='corrected' and tag==b'PCOB' and suffix=='.DAT':
                    hot=struct.unpack_from('>I',part,12)[0]
                    count=struct.unpack_from('>H',part,18)[0]
                    struct.pack_into('>I',part,20,0xffffffff if hot or not count else count-1)
            target=(output/anlz_path.lstrip('/')).with_suffix(suffix)
            target.parent.mkdir(parents=True,exist_ok=True)
            target.write_bytes(container(source,parts))
        report.append(dict(playlist=name,title=row['title'],contentID=identity,audioSHA256=digest,analysis=mode,referenceMetadata=metadata,hotcueAutoload=not no_autoload))
db.execute('update property set numberOfContents=12')
assert db.execute('pragma integrity_check').fetchone()[0]=='ok'
db.commit()
db.close()
# Preserve valid artwork references, if any.
if (app/'PIONEER/Artwork').exists():
    shutil.copytree(app/'PIONEER/Artwork',output/'PIONEER/Artwork')
if (app/'PIONEER/rekordbox/RBFLTR.DAT').exists():
    shutil.copy2(app/'PIONEER/rekordbox/RBFLTR.DAT',output/'PIONEER/rekordbox/RBFLTR.DAT')
subprocess.run(['/tmp/rb-encode-diagnostics',str(plain),str(output/'PIONEER/rekordbox/exportLibrary.db')],check=True)
files=[]
for tree in ['Contents','PIONEER']:
    for path in sorted((output/tree).rglob('*')):
        if path.is_file():
            files.append(dict(path=str(path.relative_to(output)),bytes=path.stat().st_size,sha256=hashlib.sha256(path.read_bytes()).hexdigest()))
manifest=dict(version=3,state='hardware-crash-diagnostic-unverified',tracks=12,playlists=4,files=files,comparison=report)
(output/'Recordbox-Experimental-Export.json').write_text(json.dumps(manifest,indent=2))
print('Prepared local candidate:', output, len(files), 'files; 4 variants of the same 3 byte-identical AAC tracks')
