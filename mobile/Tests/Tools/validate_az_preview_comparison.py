"""Independent encrypted-catalog and section-isolation checks for round 3.
Usage: python3 validate_az_preview_comparison.py CANDIDATE ROUND1_CANDIDATE
Uses development-only SQLCipher, never writes the candidate.
"""
from pathlib import Path
import ctypes,hashlib,json,os,struct,sys
root,source=map(Path,sys.argv[1:])
ctypes.CDLL('/Applications/rekordbox 7/rekordbox.app/Contents/MacOS/libcrypto.3.dylib',mode=ctypes.RTLD_GLOBAL)
lib=ctypes.CDLL(os.environ.get('SQLCIPHER_LIBRARY','/tmp/rb-sqlcipher-test.dylib'))
lib.sqlite3_open_v2.argtypes=[ctypes.c_char_p,ctypes.POINTER(ctypes.c_void_p),ctypes.c_int,ctypes.c_char_p]
lib.sqlite3_key.argtypes=[ctypes.c_void_p,ctypes.c_void_p,ctypes.c_int]
lib.sqlite3_exec.argtypes=[ctypes.c_void_p,ctypes.c_char_p,ctypes.c_void_p,ctypes.c_void_p,ctypes.POINTER(ctypes.c_char_p)]
db=ctypes.c_void_p();assert lib.sqlite3_open_v2(str(root/'PIONEER/rekordbox/exportLibrary.db').encode(),ctypes.byref(db),1,None)==0
password=b'r8gddnr4k847830ar6cqzbkk0el6qytmb3trbbx805jm74vez64i5o8fnrqryqls';assert lib.sqlite3_key(db,password,len(password))==0
CB=ctypes.CFUNCTYPE(ctypes.c_int,ctypes.c_void_p,ctypes.c_int,ctypes.POINTER(ctypes.c_char_p),ctypes.POINTER(ctypes.c_char_p))
def query(sql):
 rows=[]
 def callback(_,n,values,names):rows.append({names[i].decode():values[i].decode() if values[i] else None for i in range(n)});return 0
 cb=CB(callback);err=ctypes.c_char_p();assert lib.sqlite3_exec(db,sql.encode(),cb,None,ctypes.byref(err))==0,err.value
 return rows
assert query('pragma integrity_check')==[{'integrity_check':'ok'}] and query('pragma cipher_integrity_check')==[]
rows=query('select * from content order by content_id');assert len(rows)==5
assert len(query('select * from playlist'))==5
assert query('select playlist_id,content_id,sequenceNo from playlist_content order by playlist_id')==[{'playlist_id':str(i),'content_id':str(i),'sequenceNo':'1'} for i in range(1,6)]
assert all(r['isHotCueAutoLoadOn']=='1' for r in rows)
lib.sqlite3_close(db)
manifest=json.loads((root/'Recordbox-Experimental-Export.json').read_text());assert manifest['round']==3
for entry in manifest['files']:
 p=root/entry['path'];assert p.stat().st_size==entry['bytes'] and hashlib.sha256(p.read_bytes()).hexdigest()==entry['sha256']
def sections(p):
 d=p.read_bytes();assert d[:4]==b'PMAI';h,n=struct.unpack_from('>II',d,4);assert n==len(d)
 pos=h;out={}
 while pos<n:
  tag=d[pos:pos+4].decode();header,size=struct.unpack_from('>II',d,pos+4);assert 12<=header<=size and pos+size<=n
  v=d[pos:pos+size];kind=struct.unpack_from('>I',v,12)[0] if tag in ['PCOB','PCO2'] else None
  assert (tag,kind) not in out;out[(tag,kind)]=v;pos+=size
 assert pos==n;return d[:28],out
all_waves={'PWAV','PWV2','PWV3','PWV4','PWV5','PWV6','PWV7','PWVC'}
import sqlite3
c=sqlite3.connect(source/'diagnostic-catalog.sqlite');c.row_factory=sqlite3.Row
ref=c.execute('select * from content where content_id=1').fetchone();gen=c.execute('select * from content where content_id=4').fetchone()
audio_hash=hashlib.sha256((source/ref['path'].lstrip('/')).read_bytes()).hexdigest()
for index,row in enumerate(rows):
 assert hashlib.sha256((root/row['path'].lstrip('/')).read_bytes()).hexdigest()==audio_hash
 for ext in ['.DAT','.EXT','.2EX']:
  h,actual=sections((root/row['analysisDataFilePath'].lstrip('/')).with_suffix(ext))
  _,before=sections((source/ref['analysisDataFilePath'].lstrip('/')).with_suffix(ext))
  _,generated=sections((source/gen['analysisDataFilePath'].lstrip('/')).with_suffix(ext))
  base=before if index in [0,2] else generated
  expected_keys=set(base)
  if index==1:expected_keys={k for k in expected_keys if k[0] not in all_waves}
  if index==4:expected_keys.discard(('PWV4',None))
  assert set(actual)==expected_keys,(index,ext,set(actual)^expected_keys)
  assert actual[('PPTH',None)][16:].decode('utf-16-be').rstrip('\0')==row['path']
  for k,data in actual.items():
   if k[0]=='PPTH':continue
   if k[0]=='PWV4' and index in [2,3]:
    old=generated[k];assert len(data)==7224 and data[:24]==old[:24]
    for at in range(24,len(data),6):
     low,mid,high,peak=[round(v*127/255) for v in old[at:at+4]]
     peak=max(peak,low,mid,high)
     assert list(data[at:at+6])==[peak,255-peak,max(low,mid),low,mid,high]
     assert all(v<=127 for v in data[at+2:at+6])
   else:assert data==base[k],(index,k,'unrelated section changed')
print('PASS independent SQLCipher/integrity, 5 identical-audio entries, ordered playlists, all hashes/paths, waveform-free case, seven-bit preview heights and exact isolation/preservation')
