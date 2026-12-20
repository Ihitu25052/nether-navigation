# Draws text.bin (UTF-8, NUL-terminated) with the stock /NAND:C/sans32.font on a QEMU CMF Watch Pro 2 (stock 1.0.0.73
# app): attach while `emu run --gdb-port 47123` runs, stops in the UI thread at lv_obj_invalidate, opens the font with
# the stock opener, puts a black full-screen object with a label on that view's screen and refreshes. Addresses: cmf-watch-sdk
# fw/wp2-core/src/stock.rs.
set pagination off
set confirm off
file dummy.elf
target remote 127.0.0.1:47123
break *0x10129FD8
continue
delete
set $r0save = $r0
set $m = ((char*(*)(int,int,int,char*))0x101882C5)(2,4,1024,(char*)0x10201DEE)
print $m
restore text.bin binary $m+64
x/s 0x10201DEE
set $r = ((int(*)(void*,int))0x100DF9A1)($m, 0x10201DEE)
print $r
x/8wx $m
set $scr = $r0save
while (*(int*)($scr+4) != 0)
  set $scr = *(int*)($scr+4)
end
print $scr
set $bg = ((void*(*)(void*))0x10127CFD)($scr)
call ((void(*)(void*,int,int))0x101294C9)($bg,466,466)
call ((void(*)(void*,int,int,int))0x101C6F9B)($bg,0x20,0,0)
call ((void(*)(void*,int,int,int))0x101C6F9B)($bg,0x21,255,0)
set $l = ((void*(*)(void*))0x1013F5F1)($bg)
call ((void(*)(void*,int,int,int))0x101C6F9B)($l,0x57,(int)$m,0)
call ((void(*)(void*,int,int,int))0x101C6F9B)($l,0x55,0xFFFFFF,0)
call ((void(*)(void*,int))0x1014051D)($l,0)
call ((void(*)(void*,int,int))0x1012926D)($l,45,110)
call ((void(*)(void*,int,int))0x101294C9)($l,376,300)
call ((void(*)(void*,char*))0x101400A5)($l,$m+64)
call ((void(*)(void*))0x101C76A7)(0)
detach
quit
