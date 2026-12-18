"""Independently read encrypted catalog via SQLCipher and validate diagnostic payloads.
Usage: python3 validate_az_crash_comparison.py CANDIDATE SNAPSHOT_DIRECTORY
Development-only SQLCipher library path can be passed as SQLCIPHER_LIBRARY.
"""
import ctypes
import hashlib
import json
import os
from pathlib import Path
import struct
import sys

root, snapshots = map(Path, sys.argv[1:])
vendor=Path('/Applications/rekordbox 7/rekordbox.app/Contents/MacOS')
ctypes.CDLL(str(vendor/'libcrypto.3.dylib'),mode=ctypes.RTLD_GLOBAL)
lib=ctypes.CDLL(os.environ.get('SQLCIPHER_LIBRARY','/tmp/rb-sqlcipher-test.dylib'))
lib.sqlite3_open_v2.argtypes=[ctypes.c_char_p,ctypes.POINTER(ctypes.c_void_p),ctypes.c_int,ctypes.c_char_p]
lib.sqlite3_key.argtypes=[ctypes.c_void_p,ctypes.c_void_p,ctypes.c_int]
lib.sqlite3_exec.argtypes=[ctypes.c_void_p,ctypes.c_char_p,ctypes.c_void_p,ctypes.c_void_p,ctypes.POINTER(ctypes.c_char_p)]
db=ctypes.c_void_p()
assert lib.sqlite3_open_v2(str(root/'PIONEER/rekordbox/exportLibrary.db').encode(),ctypes.byref(db),1,None)==0
key=b'r8gddnr4k847830ar6cqzbkk0el6qytmb3trbbx805jm74vez64i5o8fnrqryqls'
assert lib.sqlite3_key(db,key,len(key))==0
callback_type=ctypes.CFUNCTYPE(ctypes.c_int,ctypes.c_void_p,ctypes.c_int,ctypes.POINTER(ctypes.c_char_p),ctypes.POINTER(ctypes.c_char_p))
def query(sql):
    rows=[]
    def collect(_,n,values,names):
        rows.append({names[i].decode():values[i].decode() if values[i] else None for i in range(n)})
        return 0
    callback=callback_type(collect)
    error=ctypes.c_char_p()
    assert lib.sqlite3_exec(db,sql.encode(),callback,None,ctypes.byref(error))==0,error.value
    return rows
assert query('pragma integrity_check')==[{'integrity_check':'ok'}]
assert query('pragma cipher_integrity_check')==[]
rows=query('select * from content order by content_id')
assert len(rows)==12 and len(query('select * from playlist'))==4
assert len(query('select * from playlist_content'))==12
manifest=json.loads((root/'Recordbox-Experimental-Export.json').read_text())
for item in manifest['files']:
    p=root/item['path']
    assert p.stat().st_size==item['bytes']
    assert hashlib.sha256(p.read_bytes()).hexdigest()==item['sha256']
def sections(data):
    assert data[:4]==b'PMAI' and struct.unpack_from('>I',data,8)[0]==len(data)
    pos=struct.unpack_from('>I',data,4)[0]
    result=[]
    while pos<len(data):
        h,n=struct.unpack_from('>II',data,pos+4)
        assert 12<=h<=n and pos+n<=len(data)
        result.append((data[pos:pos+4],data[pos:pos+n]))
        pos+=n
    assert pos==len(data)
    return result
for index,row in enumerate(rows):
    variant=index//3
    if variant in [0,2]:
        import sqlite3
        with sqlite3.connect(snapshots/'NEVERMORE/catalog.sqlite') as c:
            source_path=c.execute('select analysisDataFilePath from content where title=?',(row['title'],)).fetchone()[0]
        for suffix in ['.DAT','.EXT','.2EX']:
            before=sections((snapshots/'NEVERMORE'/source_path.lstrip('/')).with_suffix(suffix).read_bytes())
            after=sections((root/row['analysisDataFilePath'].lstrip('/')).with_suffix(suffix).read_bytes())
            assert [(t,d) for t,d in before if t!=b'PPTH']==[(t,d) for t,d in after if t!=b'PPTH'], 'Reference analysis was changed'
    for ext in ['.DAT','.EXT','.2EX']:
        p=(root/row['analysisDataFilePath'].lstrip('/')).with_suffix(ext)
        for tag,data in sections(p.read_bytes()):
            if tag==b'PPTH':assert data[16:].decode('utf-16-be').rstrip('\0')==row['path']
            if variant in [1,3]:
                if tag==b'PVBR':assert not any(data[12:])
                if tag==b'PQT2':assert struct.unpack_from('>I',data,48)[0]==0
                if tag==b'PCOB' and ext=='.DAT':
                    hot=struct.unpack_from('>I',data,12)[0]
                    count=struct.unpack_from('>H',data,18)[0]
                    assert struct.unpack_from('>I',data,20)[0]==(0xffffffff if hot or count==0 else count-1)
    assert int(row['isHotCueAutoLoadOn'])==(0 if variant==3 else 1)
    for foreign,table,key in [('artist_id_artist','artist','artist_id'),('album_id','album','album_id'),('genre_id','genre','genre_id'),('key_id','key','key_id'),('image_id','image','image_id')]:
        if row[foreign] and int(row[foreign])!=0:
            assert query(f'select count(*) as n from {table} where {key}={int(row[foreign])}')==[{'n':'1'}]
for i in range(3):
    hashes=[manifest['comparison'][i+v*3]['audioSHA256'] for v in range(4)]
    assert len(set(hashes))==1
lib.sqlite3_close(db)
print('PASS independent SQLCipher authentication/integrity; 12 tracks/4 playlists; all hashes/paths/analysis envelopes; correction fields; same audio across variants; no dangling metadata references')
