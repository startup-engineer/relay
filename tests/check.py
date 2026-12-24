import subprocess as sp,os,tempfile,json,time
from pathlib import Path
os.chdir(Path(__file__).resolve().parents[1])
def call(*args):
 p=sp.run(['./relay',*args],capture_output=True,text=True,timeout=12)
 if p.returncode:raise RuntimeError(p.stderr+p.stdout)
 return json.loads(p.stdout)
def start():
 host=sp.Popen(['./relay','offline','Serum2'],stdout=sp.PIPE,stderr=sp.DEVNULL,text=True)
 for _ in range(80):
  if host.poll() is not None:raise RuntimeError(host.stdout.read())
  try:
   if call('status')['pid']==host.pid:return host
  except RuntimeError:pass
  time.sleep(.05)
 host.terminate()
 raise TimeoutError('startup')
with tempfile.TemporaryDirectory() as tmp:
 os.environ['RELAY_HOME']=tmp
 for name in ['Serum2','BA-1','ValhallaRoomAU64','ValhallaSupermassive','FabFilter Pro-Q 4']:
  if Path('/Library/Audio/Plug-Ins/Components/'+name+'.component').exists():
   r=call('probe',name)
   print(r,flush=True)
   if name=='Serum2':assert r.get('verified')
 h=start()
 try:
  i=str(call('list','Main Vol')[0]['id'])
  initial=call('get',i)['value']
  call('save','initial')
  assert abs(call('set',i,'0.21')['value']-.21)<.0001
  call('restore','initial')
  assert abs(call('get',i)['value']-initial)<.0001
  call('set',i,'0.24')
  call('quit')
  assert h.wait(timeout=4)==0
  h=start()
  print('reopened',call('get',i))
  assert abs(call('get',i)['value']-.24)<.0001
  call('quit')
  assert h.wait(timeout=4)==0
 finally:
  if h.poll() is None:h.terminate()
 print('PASS: Serum edit, restore, quit and restart')
