"""LVGL binary font (lv_font_conv 'bin') reader/writer."""
import struct
class BitR:
    def __init__(s,d,pos): s.d=d; s.bit=pos*8
    def read(s,n):
        v=0
        for _ in range(n):
            b=(s.d[s.bit>>3]>>(7-(s.bit&7)))&1; v=(v<<1)|b; s.bit+=1
        return v
    def reads(s,n):
        v=s.read(n)
        return v-(1<<n) if n and v&(1<<(n-1)) else v
def tables(d):
    out={}; p=0
    while p<len(d):
        size,tag=struct.unpack_from('<I4s',d,p); out[tag.decode()]=(p,size); p+=size
        if size==0: break
    return out
def head(d,p):
    f=struct.unpack_from('<IHHHhHhHhhHHBBBBBBBBB',d,p+8)
    keys='version tables font_size ascent descent typo_ascent typo_descent line_gap min_y max_y def_adv kern_scale loc_fmt gid_fmt adv_fmt bpp xy_bits wh_bits adv_bits compression subpix'.split()
    return dict(zip(keys,f))
def cmap(d,p):
    n,=struct.unpack_from('<I',d,p+8); subs=[]
    for i in range(n):
        q=p+12+i*16
        off,start,length,gid0,nent,typ=struct.unpack_from('<IIHHHB',d,q)
        subs.append(dict(off=off,start=start,len=length,gid0=gid0,n=nent,type=typ))
    return subs
def charmap(d,p,subs):
    m={}
    for s in subs:
        q=p+s['off']
        if s['type']==2:   # format0 tiny: sequential
            for i in range(s['len']): m[s['start']+i]=s['gid0']+i
        elif s['type']==3: # sparse tiny
            for i in range(s['n']):
                dlt,=struct.unpack_from('<H',d,q+2*i); m[s['start']+dlt]=s['gid0']+i
        elif s['type']==0: # format0 full: u8 gid deltas
            for i in range(s['len']):
                g=d[q+i]
                if g: m[s['start']+i]=s['gid0']+g
        elif s['type']==1: # sparse full
            for i in range(s['n']):
                dlt,=struct.unpack_from('<H',d,q+2*i); g,=struct.unpack_from('<H',d,q+2*s['n']+2*i)
                m[s['start']+dlt]=s['gid0']+g
    return m

def loca(d,t):
    p,size=t['loca']; n,=struct.unpack_from('<I',d,p+8)
    return list(struct.unpack_from('<%dI'%n,d,p+12))
def rle_decode(br,bpp,count,first=True):
    out=[]; st='S'; prev=0; cnt=0; rdp0=True
    while len(out)<count:
        if st=='S':
            r=br.read(bpp)
            if not rdp0 and prev==r: cnt=0; st='R'
            rdp0=False; prev=r
        elif st=='R':
            v=br.read(1); cnt+=1
            if v==1:
                r=prev
                if cnt==11:
                    cnt=br.read(6)
                    if cnt!=0: st='C'
                    else: r=br.read(bpp); prev=r; st='S'
            else: r=br.read(bpp); prev=r; st='S'
        else:
            r=prev; cnt-=1
            if cnt==0: r=br.read(bpp); prev=r; st='S'
        out.append(r)
    return out
def glyph(d,t,h,loc,gid):
    gp=t['glyf'][0]+loc[gid]
    br=BitR(d,gp)
    adv=br.read(h['adv_bits']); x=br.reads(h['xy_bits']); y=br.reads(h['xy_bits'])
    w=br.read(h['wh_bits']); hh=br.read(h['wh_bits'])
    if not h['adv_fmt']: adv*=16
    px=[]
    if w*hh:
        if h['compression']==0: px=[br.read(h['bpp']) for _ in range(w*hh)]
        else:
            vals=rle_decode(br,h['bpp'],w*hh)
            if h['compression']==1:
                for r in range(1,hh):
                    for c in range(w): vals[r*w+c]^=vals[(r-1)*w+c]
            px=vals
    return dict(adv=adv,x=x,y=y,w=w,h=hh,px=px)

class BitW:
    def __init__(s): s.bits=[]
    def write(s,v,n):
        if v<0: v+=1<<n
        assert 0<=v<(1<<n),(v,n)
        for i in range(n-1,-1,-1): s.bits.append((v>>i)&1)
    def bytes(s):
        b=s.bits+[0]*(-len(s.bits)%8)
        return bytes(int(''.join(map(str,b[i:i+8])),2) for i in range(0,len(b),8))
def rle_encode(bw,vals,bpp):
    st='S'; prev=0; k=0; first=True; i=0; n=len(vals)
    while i<n:
        x=vals[i]
        if st=='S':
            bw.write(x,bpp)
            if not first and x==prev: st='R'; k=0
            first=False; prev=x; i+=1
        else:  # R
            if x==prev:
                if k+1<11: bw.write(1,1); k+=1; i+=1
                else:
                    bw.write(1,1); i+=1   # 11th repeat output
                    r=0
                    while i+r<n and vals[i+r]==prev and r<62: r+=1
                    c=r+1; bw.write(c,6); i+=r   # c-1 = r more repeats, then a literal
                    if i<n: bw.write(vals[i],bpp); prev=vals[i]; i+=1
                    st='S'
            elif k==10:
                bw.write(1,1); bw.write(0,6); bw.write(x,bpp); prev=x; st='S'; i+=1
            else:
                bw.write(0,1); bw.write(x,bpp); prev=x; st='S'; i+=1
    if st=='R' and k==10: bw.write(1,1); bw.write(0,6)   # lv_font_conv's tail
def encode_glyph(h,g):
    bw=BitW()
    bw.write(g['adv'],h['adv_bits']); bw.write(g['x'],h['xy_bits']); bw.write(g['y'],h['xy_bits'])
    bw.write(g['w'],h['wh_bits']); bw.write(g['h'],h['wh_bits'])
    w,hh=g['w'],g['h']; v=list(g['px'])
    if w*hh:
        if h['compression']==1:
            v=[g['px'][r*w+c]^(g['px'][(r-1)*w+c] if r else 0) for r in range(hh) for c in range(w)]
        if h['compression']==0:
            for x in v: bw.write(x,h['bpp'])
        else: rle_encode(bw,v,h['bpp'])
    return bw.bytes()
