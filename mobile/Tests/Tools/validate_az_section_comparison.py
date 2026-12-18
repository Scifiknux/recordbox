"""Independent encrypted-catalog and section-isolation checks for round 2.
Usage: python3 validate_az_section_comparison.py CANDIDATE ROUND1_CANDIDATE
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
rows=query('select * from content order by content_id');assert len(rows)==8
assert len(query('select * from playlist'))==8
assert query('select playlist_id,content_id,sequenceNo from playlist_content order by playlist_id')==[{'playlist_id':str(i),'content_id':str(i),'sequenceNo':'1'} for i in range(1,9)]
assert all(r['isHotCueAutoLoadOn']=='1' for r in rows)
lib.sqlite3_close(db)
manifest=json.loads((root/'Recordbox-Experimental-Export.json').read_text());assert manifest['round']==2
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
allowed=[set(),all_waves,{'PQTZ','PQT2','PSSI'},{'PCOB','PCO2'},{'PWV4'},all_waves,{'PSSI'},{'PWV6','PWV7','PWVC'}]
import sqlite3
c=sqlite3.connect(source/'diagnostic-catalog.sqlite');c.row_factory=sqlite3.Row
ref=c.execute('select * from content where content_id=1').fetchone();gen=c.execute('select * from content where content_id=4').fetchone()
audio_hash=hashlib.sha256((source/ref['path'].lstrip('/')).read_bytes()).hexdigest()
for index,row in enumerate(rows):
 assert hashlib.sha256((root/row['path'].lstrip('/')).read_bytes()).hexdigest()==audio_hash
 for ext in ['.DAT','.EXT','.2EX']:
  h,actual=sections((root/row['analysisDataFilePath'].lstrip('/')).with_suffix(ext));rh,before=sections((source/ref['analysisDataFilePath'].lstrip('/')).with_suffix(ext));_,generated=sections((source/gen['analysisDataFilePath'].lstrip('/')).with_suffix(ext))
  assert h[:8]==rh[:8] and h[12:]==rh[12:]
  assert actual[('PPTH',None)][16:].decode('utf-16-be').rstrip('\0')==row['path']
  assert set(actual)==set(before)-({('PSSI',None)} if index in [2,6] else set())
  for k,data in actual.items():
   if k[0]=='PPTH':continue
   if k[0] not in allowed[index]:assert data==before[k],(index,k,'unrelated data changed')
   elif index==5 and k[0] in ['PWV3','PWV5','PWV7']:
    width,count=struct.unpack_from('>II',data,12);header=struct.unpack_from('>I',data,4)[0]
    ref_count=struct.unpack_from('>I',before[k],16)[0];assert count==ref_count and len(data)==header+width*count
    generated_body=generated[k][header:];assert data[header:header+min(len(generated_body),count*width)]==generated_body[:count*width]
    if count*width>len(generated_body):assert data[header+len(generated_body):]==generated_body[-width:]*(count-len(generated_body)//width)
   else:assert data==generated[k],(index,k,'replacement differs')
print('PASS independent SQLCipher/integrity, 8 identical-audio entries, playlist order, complete hashes/paths, exact section isolation, unchanged reference headers, and count-aligned waveform padding')
