-- Run from the project root with Lua 5.1. No router access or clock change.
local f=assert(io.open('root/usr/lib/lua/f50dm.lua'))
local source=f:read('*a'); f:close()
local date=assert(source:match('(local function day%([^\n]+)'))
local advance=assert(source:match('(local function advance.-\nend)'))
local step,day=assert(loadstring(date..'\n'..advance..'\nreturn advance,day'))()
local function sample(r,u,d,t,same)
    return (step(r,u,d,same~=false,day(t),t))
end
local midnight=1704038400 -- 2024-01-01 00:00 UTC+8
assert(day(midnight-1)=='2023-12-31' and day(midnight)=='2024-01-01')
local r=sample(nil,100,200,midnight-1)
assert(r.month_bytes==300)
r=sample(r,100,200,midnight)
assert(r.month_bytes==0 and r.total_up+r.total_down==300)
r=sample(r,110,220,midnight+1)
r=sample(r,111,222,midnight+86400)
assert(r.month_bytes==33 and r.today_up+r.today_down==3)
r=sample(r,3,7,midnight+86401,false)
assert(r.month_bytes==43)
r=sample(r,1,1,midnight+86402)
assert(r.month_bytes==45)
r=sample(r,2,2,midnight+31*86400)
assert(r.month_bytes==2)
r=sample(r,5,6,midnight+60*86400-1)
assert(r.month_bytes==9 and r.month=='2024-02')
r=sample(r,6,7,midnight+60*86400)
assert(r.month_bytes==2 and r.month=='2024-03')
for _,start in ipairs({midnight-1,midnight}) do
    local old={since=start,day=day(midnight),total_up=60,total_down=90,
        today_up=6,today_down=9,up=10,down=20}
    local current=sample(old,11,22,midnight+10)
    assert(current.month_bytes==(start==midnight and 153 or 18))
    local before=current.month_bytes
    assert(sample(current,11,22,midnight+11).month_bytes==before)
end
print('calendar, migration, daily rollover, reboot and counter reset OK')
