-- SPDX-License-Identifier: MIT
-- Terminal-side IPv4/IPv6 counters. Never uses the driver's broken station bytes.
local M = {}
local json = require 'luci.jsonc'
local fs = require 'nixio.fs'
local nixio = require 'nixio'
local ubus = require 'ubus'
local BASE, RUN, TABLE = '/etc/f50dm', '/tmp/f50dm', 'f50dm'
local function read(path)
    local f = io.open(path, 'r'); if not f then return nil end
    local s = f:read('*a'); f:close(); return s
end
local function decode(s) local ok, v = pcall(json.parse, s or ''); return ok and type(v)=='table' and v or nil end
local function quote(s) return '"' .. tostring(s):gsub('\\','\\\\'):gsub('"','\\"') .. '"' end
local function command(cmd)
    local f = io.popen(cmd .. ' 2>/dev/null', 'r'); if not f then return '' end
    local s = f:read('*a'); f:close(); return s or ''
end
local function atomic(path, data)
    local f, e = io.open(path .. '.new', 'w'); if not f then error(e) end
    assert(f:write(data)); assert(f:close()); assert(os.rename(path .. '.new', path))
end
local function mac(s)
    if type(s)~='string' then return nil end
    s=s:lower()
    if #s~=17 or not s:match('^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$') then return nil end
    local first=tonumber(s:sub(1,2),16)
    if first%2==1 or s=='00:00:00:00:00:00' then return nil end
    return s
end
local function id(m) return (m:gsub(':','')) end
local function uptime() return tonumber((read('/proc/uptime') or ''):match('^[%d.]+')) or 0 end
local function day(t) return os.date('!%Y-%m-%d', (t or os.time())+28800) end
local function nft(text)
    local path=RUN..'/transaction.'..nixio.getpid()
    atomic(path..'.nft', text)
    local rc=os.execute('nft -f '..path..'.nft >'..path..'.out 2>&1')
    local err=read(path..'.out') or ''
    fs.unlink(path..'.nft');fs.unlink(path..'.out')
    if rc~=0 then error('内核规则更新失败：'..err:sub(1,300)) end
end
local function buscall(bus, object, method, args)
    local ok, v = pcall(bus.call, bus, object, method, args or {})
    return ok and v or nil
end
local function config()
    -- Native ucode UCI runs outside rpcd; recursively calling rpcd's UCI
    -- object from an executable RPC plugin can deadlock the dispatcher.
    local all=decode(command('/usr/libexec/f50dm-uci get'))
    if not all then error('设备配置读取失败') end
    local devices, protected={},{}
    local p=(all.main or {}).protected_mac or {}
    if type(p)=='string' then p={p} end
    for _, m in ipairs(p) do if mac(m) then protected[mac(m)]=true end end
    for section,s in pairs(all) do
        local m=mac(s.mac)
        if s['.type']=='device' and m then devices[m]={name=s.name or '', blocked=s.blocked=='1', section=section} end
    end
    return devices, protected
end
local function hosts()
    local out, byip={},{}
    for line in (read('/tmp/dhcp.leases') or ''):gmatch('[^\n]+') do
        local m, ip, name=line:match('^%S+%s+(%S+)%s+(%S+)%s+(%S+)')
        m=mac(m)
        if m then out[m]={ip=ip, hostname=name~='*' and name or ''}; byip[ip]=m end
    end
    for line in command('ip neigh show dev br-lan; ip -6 neigh show dev br-lan'):gmatch('[^\n]+') do
        local ip, m=line:match('^(%S+).-lladdr%s+(%S+)'); m=mac(m)
        if m then
            byip[ip]=m; out[m]=out[m] or {hostname=''}
            if not ip:find(':',1,true) then out[m].ip=ip end
        end
    end
    return out, byip
end
-- Guard established management connections, plus the pinned installation MAC.
-- No client-supplied "my MAC"/IP is trusted for this check.
local function guards(byip, protected)
    local localips={}
    for ip in command('ip -o address show dev br-lan'):gmatch('inet6?%s+([^/%s]+)') do localips[ip]=true end
    for line in (read('/proc/net/nf_conntrack') or ''):gmatch('[^\n]+') do
        if line:find('ESTABLISHED',1,true) then
            local src,dst,port=line:match('src=(%S+)%s+dst=(%S+)%s+sport=%d+%s+dport=(%d+)')
            if localips[dst] and (port=='22' or port=='80' or port=='443') and byip[src] then protected[byip[src]]=true end
        end
    end
    -- This vendor kernel may omit nf_conntrack's proc file after reboot.
    -- Actual listening-side TCP sockets remain authoritative in that case.
    if not fs.access('/proc/net/nf_conntrack') then
        for line in command('netstat -nt'):gmatch('[^\n]+') do
            local localep,remoteep=line:match('^tcp6?%s+%d+%s+%d+%s+(%S+)%s+(%S+)%s+ESTABLISHED')
            if localep then
                local localip,port=localep:match('^(.*):(%d+)$')
                local remoteip=remoteep:match('^(.*):%d+$')
                localip=(localip or ''):gsub('^%[',''):gsub('%]$',''):gsub('^::ffff:',''):gsub('%%.*$','')
                remoteip=(remoteip or ''):gsub('^%[',''):gsub('%]$',''):gsub('^::ffff:',''):gsub('%%.*$','')
                if localips[localip] and (port=='22' or port=='80' or port=='443') and byip[remoteip] then protected[byip[remoteip]]=true end
            end
        end
    end
    return protected
end
local function wifi(bus)
    local online, aps={},{}
    for _, object in ipairs(bus:objects() or {}) do
        if object:match('^hostapd%.') then
            aps[#aps+1]=object
            local r=buscall(bus,object,'get_clients')
            for raw, c in pairs(r and r.clients or {}) do
                local m=mac(raw)
                if m and c.assoc~=false then online[m]={interface=object:sub(9), wireless=true} end
            end
        end
    end
    -- Only REACHABLE neighbours are evidence for non-wireless clients.
    for line in command('ip neigh show dev br-lan nud reachable'):gmatch('[^\n]+') do
        local m=mac(line:match('lladdr%s+(%S+)'))
        if m and not online[m] then
            -- A station disappearing from hostapd must not remain online via ARP.
            local onwifi=false
            for f in command('bridge fdb show br br-lan'):gmatch('[^\n]+') do
                if f:sub(1,17):lower()==m and f:match('dev%s+wlan') then onwifi=true end
            end
            if not onwifi then online[m]={interface='有线连接', wireless=false} end
        end
    end
    return online, aps
end
local function ports()
    local out={}
    for name in fs.dir('/sys/class/net/br-lan/brif') or function() end do
        if name:match('^[%w_.-]+$') then out[#out+1]=name end
    end
    table.sort(out); return out
end
local function snapshot()
    return decode(command('nft -j list table netdev '..TABLE))
end
local function tableinfo(s)
    local counters, gen={},nil
    for _, row in ipairs(s and s.nftables or {}) do
        if row['table'] then gen=row['table'].comment end
        if row.counter then counters[row.counter.name]=tonumber(row.counter.bytes) or 0 end
    end
    return counters,gen
end
local function make_table(p, generation)
    local t={'add table netdev '..TABLE..' { comment '..quote(generation)..'; }',
        'add set netdev '..TABLE..' blocked { type ether_addr; }'}
    for i, dev in ipairs(p) do
        for _,dir in ipairs({'ingress','egress'}) do
            local chain=(dir=='ingress' and 'in' or 'out')..i
            t[#t+1]='add chain netdev '..TABLE..' '..chain..' { type filter hook '..dir..' device '..quote(dev)..' priority -500; policy accept; }'
            t[#t+1]='add rule netdev '..TABLE..' '..chain..' ether '..(dir=='ingress' and 'saddr' or 'daddr')..' @blocked drop'
        end
    end
    nft(table.concat(t,'\n')..'\n')
end
local function add_counters(known,counters,p)
    local t={}
    for m in pairs(known) do
        for _,dir in ipairs({'u','d'}) do
            local name=dir..'_'..id(m)
            if counters[name]==nil then
                t[#t+1]='add counter netdev '..TABLE..' '..name
                for i in ipairs(p) do
                    t[#t+1]='add rule netdev '..TABLE..' '..(dir=='u' and 'in' or 'out')..i..' ether type { ip, ip6 } ether '..(dir=='u' and 'saddr' or 'daddr')..' '..m..' counter name '..name
                end
            end
        end
    end
    if #t>0 then nft(table.concat(t,'\n')..'\n') end
end
local function set_blocked(cfg, protected)
    local blocked={}
    for m,c in pairs(cfg) do if c.blocked and not protected[m] then blocked[#blocked+1]=m end end
    table.sort(blocked)
    local text='flush set netdev '..TABLE..' blocked\n'
    if #blocked>0 then text=text..'add element netdev '..TABLE..' blocked { '..table.concat(blocked,', ')..' }\n' end
    nft(text)
    return blocked
end
local function host_ban(bus,aps,m,ms,deauth)
    local ok=0
    for _,ap in ipairs(aps) do
        -- hostapd returns a successful empty response: Lua ubus represents
        -- this as nil without an error code. Do not mistake it for failure.
        local called, result, code=pcall(bus.call,bus,ap,'del_client',{addr=m,reason=5,deauth=deauth,ban_time=ms})
        if called and (result~=nil or code==nil or code==0) then ok=ok+1 end
    end
    return ok
end
local function empty_state() return {version=1, since=os.time(), devices={}} end
local function advance(r,u,d,same_epoch,today,now)
    r=r or {total_up=0,total_down=0,today_up=0,today_down=0,day=today,since=now}
    local du,dd
    if same_epoch and r.up~=nil then
        du=u>=r.up and u-r.up or u;dd=d>=r.down and d-r.down or d
    else du=u;dd=d end
    if r.day~=today then r.today_up=0;r.today_down=0;r.day=today end
    -- v0.1 has lifetime and daily counters only. Never assume that
    -- lifetime traffic predating this calendar month belongs to it.
    local month=today:sub(1,7)
    if r.month~=month or type(r.month_bytes)~='number' then
        if not r.month and r.since and day(r.since):sub(1,7)==month then
            r.month_bytes=r.total_up+r.total_down
        elseif not r.month then
            r.month_bytes=r.today_up+r.today_down
        else
            r.month_bytes=0
        end
        r.month=month
    end
    r.month_bytes=r.month_bytes+du+dd
    r.total_up=r.total_up+du;r.total_down=r.total_down+dd
    r.today_up=r.today_up+du;r.today_down=r.today_down+dd
    r.up=u;r.down=d
    return r,du,dd
end
local function valid_state(s) return s and s.version==1 and type(s.devices)=='table' and type(s.since)=='number' end
local function load_state()
    for _,path in ipairs({RUN..'/state.json',BASE..'/totals.json',BASE..'/totals.json.bak'}) do
        local s=decode(read(path))
        if valid_state(s) then return s end
    end
    if fs.access(BASE..'/totals.json') or fs.access(BASE..'/totals.json.bak') then error('累计数据文件损坏，已停止计量以防覆盖；请恢复备份') end
    return empty_state()
end
local function persist(s)
    local old=read(BASE..'/totals.json')
    if valid_state(decode(old)) then atomic(BASE..'/totals.json.bak',old) end
    atomic(BASE..'/totals.json', json.stringify(s))
end
function M.status()
    local s=decode(read(RUN..'/status.json')) or {devices={},error='采集服务尚未启动'}
    s.server_now=os.time()
    if os.time()-(s.updated or 0)>10 then s.error='采集数据已过期，请检查设备管理服务' end
    return s
end
function M.action(op, raw, name)
    local m=mac(raw); if not m then return {error='设备地址无效'} end
    if op~='rename' and op~='kick' and op~='block' and op~='unblock' then return {error='不支持的操作'} end
    local cfg, protected=config(); local h,byip=hosts(); protected=guards(byip,protected)
    local bus=ubus.connect(); if not bus then return {error='系统连接服务不可用'} end
    local online,aps=wifi(bus)
    if op~='rename' and op~='unblock' and protected[m] then bus:close(); return {error='此设备正在用于管理路由器，已阻止断线操作'} end
    if op=='rename' and (type(name)~='string' or #name>192 or name:find('[%z\1-\31\127]')) then bus:close(); return {error='备注最多 64 个汉字，不能包含控制字符'} end
    local state=decode(read(RUN..'/state.json')) or {}
    if not online[m] and not cfg[m] and not h[m] and not (state.devices or {})[m] then bus:close(); return {error='设备不存在，请刷新页面'} end
    if op=='kick' then
        if not online[m] or not online[m].wireless then bus:close(); return {error='此设备未连接无线网络，无法踢下线'} end
        local n=host_ban(bus,aps,m,10000,true); bus:close()
        return n>0 and {ok=true,message='已请求断开，10 秒后允许重新连接'} or {error='无线驱动未接受断开请求'}
    end
    if op=='rename' or op=='block' or op=='unblock' then
        if op~='rename' and not snapshot() then bus:close(); return {error='计量与封禁服务未就绪，未修改配置'} end
        local path=RUN..'/uci.'..nixio.getpid()..'.json'
        atomic(path,json.stringify({mac=m,op=op,name=name,section='d'..id(m)}))
        local ok=os.execute('/usr/libexec/f50dm-uci set < '..path..' >'..path..'.out 2>&1')==0
        fs.unlink(path);fs.unlink(path..'.out')
        if not ok then bus:close(); return {error='保存设备配置失败'} end
        if op~='rename' then
            cfg=config(); set_blocked(cfg,protected)
            local n=host_ban(bus,aps,m,op=='block' and 90000 or 0,op=='block')
            bus:close()
            return {ok=true,message=op=='block' and (n>0 and '已封禁并禁止重新连接' or '已阻止网络访问；无线拒绝重连尚未生效') or '已解除封禁，可重新连接'}
        end
    end
    bus:close(); return {ok=true,message='设备备注已保存'}
end
function M.daemon()
    fs.mkdirr(RUN); fs.mkdirr(BASE)
    local s=load_state(); local boot=(read('/proc/sys/kernel/random/boot_id') or ''):gsub('%s','')
    local bus=assert(ubus.connect()); local last_flush,last_enforce=uptime(),-100
    -- nixio on this firmware supports signal dispositions, not Lua callbacks.
    -- rc.common requests a graceful checkpoint through a private stop marker.
    while not fs.access(RUN..'/stop') do
        local ok,err=pcall(function()
            local now,mono=os.time(),uptime(); local today=day(now)
            local cfg,protected=config(); local h,byip=hosts(); protected=guards(byip,protected)
            local online,aps=wifi(bus); local p=ports()
            if #p==0 then error('未找到局域网接入接口') end
            local signature={}
            for _,dev in ipairs(p) do signature[#signature+1]=dev..':'..(read('/sys/class/net/'..dev..'/ifindex') or ''):gsub('%s','') end
            signature=table.concat(signature,',')
            local snap=snapshot(); local counters,gen=tableinfo(snap)
            if snap and gen and s.ports and s.ports~=signature then
                -- A Wi-Fi recreation changes ifindex. Account old counters
                -- before reattaching hooks, retaining lifetime totals.
                for m,r in pairs(s.devices) do
                    local u,d=counters['u_'..id(m)],counters['d_'..id(m)]
                    if u and d then s.devices[m]=advance(r,u,d,s.epoch==boot..':'..gen,today,now) end
                end
                nft('delete table netdev '..TABLE..'\n');snap=nil;gen=nil
            end
            if not snap or not gen then
                if snap then error('同名内核表不属于本插件，拒绝覆盖') end
                gen=boot..':'..tostring(mono); make_table(p,gen)
                counters={}; last_enforce=-100
            end
            local known={}; local count=0
            for _,source in ipairs({s.devices,h,cfg,online}) do
                for m in pairs(source) do if mac(m) and not known[m] and count<512 then known[m]=true;count=count+1 end end
            end
            add_counters(known,counters,p)
            -- Read again so new counters have an explicit, real baseline.
            counters,gen=tableinfo(snapshot())
            if not gen then error('无法读取真实内核计数器') end
            if mono-last_enforce>=20 then
                -- Serialize transactions and UCI control operations.
                local rc=os.execute('flock -x /var/lock/f50dm.lock /usr/libexec/f50dm enforce >'..RUN..'/enforce.out 2>&1')
                if rc~=0 then error('封禁规则同步失败：'..(read(RUN..'/enforce.out') or ''):sub(1,200)) end
                last_enforce=mono
            end
            local rows={}; local sum,monthly,online_count=0,0,0
            local month=today:sub(1,7)
            if s.month~=month then
                local first=day(s.since)
                s.month_start=not s.month and (first:sub(1,7)==month and first or today) or month..'-01'
                s.month=month
            end
            local epoch=boot..':'..gen
            local dt=(s.epoch==epoch and mono-(s.mono or mono) or 0)
            for m in pairs(known) do
                local u,d=counters['u_'..id(m)],counters['d_'..id(m)]
                if u==nil or d==nil then error('设备计数器缺失，未使用替代数据') end
                local r,du,dd=advance(s.devices[m],u,d,s.epoch==epoch,today,now)
                s.devices[m]=r
                if online[m] then online_count=online_count+1 end
                local c=cfg[m] or {}; local host=h[m] or {}
                if host.hostname and host.hostname~='' then r.hostname=host.hostname end
                r.ip=host.ip or r.ip
                rows[#rows+1]={mac=m,ip=host.ip or r.ip or '',hostname=r.hostname or '',
                    name=c.name~='' and c.name or r.hostname or '',online=online[m]~=nil,
                    wireless=online[m] and online[m].wireless or false,
                    blocked=c.blocked or false,protected=protected[m] or false,
                    up_rate=dt>0 and du/dt or nil,down_rate=dt>0 and dd/dt or nil,
                    today=r.today_up+r.today_down,monthly=r.month_bytes,total=r.total_up+r.total_down,
                    total_up=r.total_up,total_down=r.total_down,since=r.since}
                sum=sum+r.today_up+r.today_down;monthly=monthly+r.month_bytes
            end
            table.sort(rows,function(a,b)
                if a.online~=b.online then return a.online end
                if a.blocked~=b.blocked then return a.blocked end
                return a.mac<b.mac
            end)
            s.epoch=epoch;s.mono=mono;s.ports=signature
            atomic(RUN..'/state.json',json.stringify(s))
            atomic(RUN..'/status.json',json.stringify({version='0.2.1',updated=now,devices=rows,
                online=online_count,today=sum,day=today,monthly=monthly,month_start=s.month_start,since=s.since,interfaces=p,
                sample_seconds=2,checkpoint_seconds=300,timezone='Asia/Shanghai',
                scope='接入接口上的设备 IPv4/IPv6 单播收发，包含局域网和路由器管理流量；不等同运营商计费。',
                health='正常'}))
            if mono-last_flush>=300 then persist(s);last_flush=mono end
        end)
        if not ok then
            atomic(RUN..'/status.json',json.stringify({error=tostring(err),updated=os.time(),devices={}}))
            io.stderr:write(tostring(err)..'\n')
        end
        if not fs.access(RUN..'/stop') then nixio.nanosleep(2) end
    end
    persist(s);bus:close();atomic(RUN..'/stopped','1')
end
function M.enforce()
    fs.mkdirr(RUN)
    local cfg,protected=config();local _,byip=hosts();protected=guards(byip,protected)
    if not snapshot() then return end
    set_blocked(cfg,protected)
    local bus=assert(ubus.connect());local _,aps=wifi(bus)
    for m,c in pairs(cfg) do if c.blocked and not protected[m] then host_ban(bus,aps,m,90000,true) end end
    bus:close()
end
function M.flush()
    local s=decode(read(RUN..'/state.json')); if valid_state(s) then persist(s);return {ok=true} end
    return {error='没有可保存的计量数据'}
end
function M.release()
    local cfg=config();local bus=assert(ubus.connect());local _,aps=wifi(bus)
    for m,c in pairs(cfg) do if c.blocked then host_ban(bus,aps,m,0,false) end end
    bus:close(); os.execute('nft delete table netdev '..TABLE..' 2>/dev/null')
end
M.valid_mac=mac
M.day=day
M.advance=advance
return M
