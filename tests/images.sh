#!/bin/bash
for f in /tmp/cap/*.png; do
  python3 - "$f" <<'P'
import subprocess,sys,base64,re
f=sys.argv[1]
o=subprocess.run(['sips','-g','pixelWidth','-g','pixelHeight',f],capture_output=True,text=True).stdout
w,h=map(int,re.findall(r': (\d+)',o))
s=f.replace('.png','.jpg')
subprocess.run(['sips','-c',str(min(h,900 if 'reglages' in f or 'centre.' in f else 330)),'1000','--cropOffset','1',str((w-1000) if 'centre.' in f else (w-1000)//2),'-s','format','jpeg','-s','formatOptions','70',f,'--out',s],capture_output=True)
b=base64.b64encode(open(s,'rb').read()).decode()
n=f.split('/')[-1][:-4]
print('TAILLE',n,w,h)
for i in range(0,len(b),4000): print('IMG',n,b[i:i+4000])
P
done
