import sys;sys.path.insert(0,__import__('os').path.dirname(__file__));import lvf
from PIL import Image
def load(path):
    d=open(path,'rb').read();t=lvf.tables(d);h=lvf.head(d,0)
    m=lvf.charmap(d,t['cmap'][0],lvf.cmap(d,t['cmap'][0]));loc=lvf.loca(d,t)
    return d,t,h,m,loc
def render(path,lines,out,scale=2):
    d,t,h,m,loc=load(path)
    W=900;H=60*len(lines)+20;im=Image.new('L',(W,H),0)
    for li,s in enumerate(lines):
        pen=10*16; base=20+li*60+43
        for ch in s:
            g=m.get(ord(ch))
            if g is None:
                for yy in range(base-30,base): 
                    for xx in (pen//16,pen//16+14): im.putpixel((xx,yy),255)
                pen+=18*16;continue
            gl=lvf.glyph(d,t,h,loc,g)
            for r in range(gl['h']):
                for c in range(gl['w']):
                    v=gl['px'][r*gl['w']+c]
                    if v: im.putpixel((pen//16+gl['x']+c, base-gl['y']-gl['h']+r), v*85)
            pen+=gl['adv']
    im=im.resize((W*scale//2,H*scale//2));im.save(out)
if __name__=='__main__':
    render(sys.argv[1],sys.argv[3:],sys.argv[2])
