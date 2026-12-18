"""Round 4: generated scrolling-waveform color comparisons.
Usage: python3 prepare_az_color_comparison.py ROUND3_CANDIDATE NEW_LOCAL_OUTPUT
Never writes a USB. Requires the native /tmp/rb-encode-diagnostics harness.
"""
from pathlib import Path
import hashlib,json,shutil,sqlite3,struct,subprocess,sys
source,output=map(lambda s:Path(s).resolve(),sys.argv[1:])
assert not str(output).startswith('/Volumes/') and not output.exists()
output.mkdir(parents=True);(output/'Contents').mkdir();(output/'PIONEER/rekordbox').mkdir(parents=True)
plain=output/'diagnostic-catalog.sqlite';shutil.copy2(source/'diagnostic-catalog.sqlite',plain)
c=sqlite3.connect(plain);c.row_factory=sqlite3.Row
reference=dict(c.execute('select * from content where content_id=3').fetchone())
generated=dict(c.execute('select * from content where content_id=4').fetchone())
assert reference['title']==generated['title']
def parse(data):
 assert data[:4]==b'PMAI' and struct.unpack_from('>I',data,8)[0]==len(data)
 pos=struct.unpack_from('>I',data,4)[0];parts=[]
 while pos<len(data):
  h,n=struct.unpack_from('>II',data,pos+4);assert 12<=h<=n and pos+n<=len(data)
  parts.append(bytes(data[pos:pos+n]));pos+=n
 return parts

def key(part):
 tag=part[:4]
 return (tag,struct.unpack_from('>I',part,12)[0] if tag in [b'PCOB',b'PCO2'] else None)

def path_tag(path):
 body=(path+'\0').encode('utf-16-be');return b'PPTH'+struct.pack('>III',16,len(body)+16,len(body))+body

def analysis_path(path):
 value=0
 for unit in struct.unpack('>'+'H'*(len(path.encode('utf-16-be'))//2),path.encode('utf-16-be')):value=(((value*0x5bc9+unit)&0xffffffff)*0x93b5+unit)&0xffffffff
 value%=200003;folder=(value&1)|((value>>1)&2)|((value>>4)&12)|((value>>5)&16)|((value>>8)&32)|((value>>10)&64)
 return f'/PIONEER/USBANLZ/P{folder:03X}/{value:08X}/ANLZ0000.DAT'

waves={b'PWAV',b'PWV2',b'PWV3',b'PWV4',b'PWV5',b'PWV6',b'PWV7',b'PWVC'}
# Native code produces the exact current waveform encodings from PCM and hardware bins.
audio=source/generated['path'].lstrip('/')
hardware=(source/reference['analysisDataFilePath'].lstrip('/')).with_suffix('.2EX')
tag_root=output/'native-waveform-tags'
subprocess.run(['/tmp/rb-generate-waveform-colors',str(audio),str(hardware),str(tag_root)],check=True)
variants=[('30 Rekordbox detail control','reference'),
 ('31 New colors - audio analysis','pcm'),
 ('32 New colors - hardware bands','hardware'),
 ('33 Previous generated baseline','previous')]
for table in ['content','playlist','playlist_content','history','history_content','cue']:c.execute('delete from '+table)
report=[];hashes=set();paths=set()
for identity,(name,mode) in enumerate(variants,1):
 row=reference.copy();audio_path=f'/Contents/color-test-{identity:02}.m4a';anlz_path=analysis_path(audio_path)
 assert anlz_path not in paths;paths.add(anlz_path)
 row.update(content_id=identity,masterContentId=identity,path=audio_path,fileName=Path(audio_path).name,analysisDataFilePath=anlz_path)
 c.execute('insert into content('+','.join(row)+') values('+','.join('?'*len(row))+')',list(row.values()))
 c.execute('insert into playlist values(?,?,?,NULL,0,0)',(identity,identity-1,name));c.execute('insert into playlist_content values(?,?,1)',(identity,identity))
 audio=source/reference['path'].lstrip('/');digest=hashlib.sha256(audio.read_bytes()).hexdigest();hashes.add(digest);shutil.copy2(audio,output/audio_path.lstrip('/'))
 file_specs=[]
 for ext in ['.DAT','.EXT','.2EX']:
  original=(source/reference['analysisDataFilePath'].lstrip('/')).with_suffix(ext).read_bytes()
  generated_parts=parse((source/generated['analysisDataFilePath'].lstrip('/')).with_suffix(ext).read_bytes())
  parts=[];changes=[]
  selected=parse(original) if mode=='reference' else generated_parts
  for old in selected:
   tag=old[:4]
   part=path_tag(audio_path) if tag==b'PPTH' else old
   if tag in waves and mode in ['pcm','hardware']:
    part=(tag_root/mode/(tag.decode()+'.tag')).read_bytes()
    changes.append({'tag':tag.decode(),'sha256':hashlib.sha256(part).hexdigest()})
   parts.append(part)
  data=bytearray(original[:28])+b''.join(parts);struct.pack_into('>I',data,8,len(data))
  target=(output/anlz_path.lstrip('/')).with_suffix(ext);target.parent.mkdir(parents=True,exist_ok=True);target.write_bytes(data)
  file_specs.append({'path':str(target.relative_to(output)),'referencePath':str((source/reference['analysisDataFilePath'].lstrip('/')).with_suffix(ext).relative_to(source)),'changes':changes})
 report.append({'playlist':name,'title':row['title'],'contentID':identity,'audioSHA256':digest,'mode':mode,'files':file_specs})
assert len(hashes)==1
c.execute('update property set numberOfContents=?',(len(variants),));c.commit();assert c.execute('pragma integrity_check').fetchone()[0]=='ok';c.close()
if (source/'PIONEER/Artwork').exists():shutil.copytree(source/'PIONEER/Artwork',output/'PIONEER/Artwork')
shutil.copy2(source/'PIONEER/rekordbox/RBFLTR.DAT',output/'PIONEER/rekordbox/RBFLTR.DAT')
subprocess.run(['/tmp/rb-encode-diagnostics',str(plain),str(output/'PIONEER/rekordbox/exportLibrary.db')],check=True)
files=[]
for tree in ['Contents','PIONEER']:
 for p in sorted((output/tree).rglob('*')):
  if p.is_file():files.append({'path':str(p.relative_to(output)),'bytes':p.stat().st_size,'sha256':hashlib.sha256(p.read_bytes()).hexdigest()})
manifest={'version':5,'state':'hardware-crash-diagnostic-unverified','round':4,'tracks':len(variants),'playlists':len(variants),'files':files,'comparison':report}
(output/'Recordbox-Experimental-Export.json').write_text(json.dumps(manifest,indent=2))
print('Prepared 4 one-song waveform color comparisons:',output)
