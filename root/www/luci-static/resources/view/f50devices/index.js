'use strict';
'require view';
'require rpc';
'require poll';
'require ui';

var getStatus = rpc.declare({ object: 'luci.f50devices', method: 'status', expect: {} });
var renameDevice = rpc.declare({ object: 'luci.f50devices', method: 'rename', params: ['mac', 'name'], expect: {} });
var controlDevice = rpc.declare({ object: 'luci.f50devices', method: 'control', params: ['mac', 'op'], expect: {} });

function bytes(n, rate) {
    if (!Number.isFinite(n) || n < 0) return '—';
    var units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'], i = 0;
    while (n >= 1024 && i < units.length - 1) { n /= 1024; i++; }
    return (i ? n.toFixed(n < 10 ? 2 : 1) : Math.round(n)) + ' ' + units[i] + (rate ? '/s' : '');
}
function icon(computer) {
    return E('span', { 'class': 'f50-icon', 'aria-hidden': 'true' }, [
        E('span', { 'class': computer ? 'f50-laptop' : 'f50-phone' })
    ]);
}
function setText(el, value) { value = String(value); if (el.textContent !== value) el.textContent = value; }

return view.extend({
    cards: null,
    devices: null,
    pending: null,
    load: function() { return getStatus(); },
    handleSaveApply: null,
    handleSave: null,
    handleReset: null,
    notify: function(text, error) { ui.addNotification(null, E('p', {}, text), error ? 'error' : 'info'); },
    refresh: function() {
        return getStatus().then(L.bind(this.update, this)).catch(L.bind(function() {
            this.showError('连接暂时中断，正在等待路由器恢复。');
        }, this));
    },
    showError: function(text) {
        this.notice.hidden = false; setText(this.notice, text);
        setText(this.onlineValue, '—'); setText(this.todayValue, '—'); setText(this.monthValue, '—');
        Object.keys(this.cards || {}).forEach(L.bind(function(m) {
            var c = this.cards[m]; setText(c.down, '—');setText(c.up, '—');
            [c.kick,c.block].forEach(function(b) { b.disabled = true; });
        }, this));
    },
    edit: function(m) {
        var d = this.devices[m], input = E('input', { type: 'text', 'class': 'cbi-input-text', maxlength: 64, value: d.name || d.hostname || '', placeholder: '例如：我的一加、客厅电脑' });
        ui.showModal('设备备注', [
            E('p', { 'class': 'f50-subtle' }, '给设备起一个容易辨认的名字，重启后仍然保留。'),
            E('label', {}, [E('span', { 'class': 'f50-field-label' }, '备注名称'), input]),
            E('p', { 'class': 'f50-subtle' }, m.toUpperCase()),
            E('div', { 'class': 'right' }, [
                E('button', { 'class': 'btn', click: ui.hideModal }, '取消'), ' ',
                E('button', { 'class': 'btn cbi-button-positive', click: L.bind(function(ev) {
                    var button = ev.currentTarget; button.disabled = true;
                    renameDevice(m, input.value.trim()).then(L.bind(function(r) {
                        if (r.error) throw new Error(r.error);
                        ui.hideModal(); this.notify(r.message || '备注已保存'); return this.refresh();
                    }, this)).catch(L.bind(function(e) { button.disabled = false; this.notify(e.message || '保存失败', true); }, this));
                }, this) }, '保存备注')
            ])
        ]);
        input.focus(); input.select();
    },
    confirm: function(m, op) {
        var d = this.devices[m], name = d.name || d.hostname || '未命名设备';
        var heading = op === 'kick' ? '踢下线' : op === 'block' ? '封禁设备' : '解除封禁';
        var message = op === 'kick' ? '将断开这台设备的无线连接，10 秒后允许重新连接。' : op === 'block' ? '将断开连接并禁止此地址重新连接，封禁会在重启后继续生效。' : '解除后，设备可以重新连接无线网络。';
        ui.showModal(heading, [
            E('p', {}, name + ' · ' + (d.ip || '尚未分配地址')),
            E('p', {}, message),
            E('p', { 'class': 'f50-subtle' }, '设备地址：' + m.toUpperCase()),
            E('div', { 'class': 'right' }, [
                E('button', { 'class': 'btn', click: ui.hideModal }, '取消'), ' ',
                E('button', { 'class': 'btn ' + (op === 'unblock' ? 'cbi-button-positive' : 'cbi-button-negative'), click: L.bind(function(ev) {
                    var button = ev.currentTarget; button.disabled = true; this.pending[m] = true;
                    controlDevice(m, op).then(L.bind(function(r) {
                        if (r.error) throw new Error(r.error);
                        ui.hideModal(); this.notify(r.message || '操作已提交'); return this.refresh();
                    }, this)).catch(L.bind(function(e) { button.disabled = false; this.notify(e.message || '操作失败', true); }, this))
                        .finally(L.bind(function() { delete this.pending[m]; }, this));
                }, this) }, heading)
            ])
        ]);
    },
    createCard: function(d) {
        var m = d.mac, c = {};
        c.name = E('h3', { 'class': 'f50-device-name' });
        c.address = E('span'); c.badge = E('span', { 'class': 'f50-badge' });
        c.mac = E('div', { 'class': 'f50-mac' }, m.toUpperCase());
        c.today = E('strong'); c.total = E('strong'); c.down = E('strong'); c.up = E('strong');
        c.edit = E('button', { 'class': 'f50-edit', title: '修改设备备注', 'aria-label': '修改设备备注', click: L.bind(this.edit, this, m) }, '✎');
        c.kick = E('button', { 'class': 'btn f50-kick', click: L.bind(this.confirm, this, m, 'kick') }, '踢下线');
        c.block = E('button', { 'class': 'btn f50-block', click: L.bind(function() { this.confirm(m, this.devices[m].blocked ? 'unblock' : 'block'); }, this) });
        c.protect = E('span', { 'class': 'f50-protect' }, '管理设备已保护');
        c.icon = icon(/windows|laptop|desktop|电脑|macbook|pc\b/i.test(d.name + ' ' + d.hostname));
        function stat(label, value, cls) { return E('div', { 'class': 'f50-stat ' + (cls || '') }, [E('span', {}, label), value]); }
        c.root = E('article', { 'class': 'f50-card', 'data-mac': m }, [
            E('div', { 'class': 'f50-card-head' }, [c.icon, E('div', { 'class': 'f50-identity' }, [c.name, E('div', { 'class': 'f50-address' }, [c.address, c.badge]), c.mac]), c.edit]),
            E('div', { 'class': 'f50-stats' }, [stat('今日流量', c.today), stat('累计流量', c.total), stat('↓ 实时下载', c.down, 'f50-download'), stat('↑ 实时上传', c.up)]),
            E('div', { 'class': 'f50-card-foot' }, [c.protect, E('div', { 'class': 'f50-actions' }, [c.kick,c.block])])
        ]);
        return c;
    },
    update: function(s) {
        if (!s || s.error || !Array.isArray(s.devices) || (s.server_now - s.updated > 10)) {
            this.showError(s && s.error || '暂时无法获取真实设备数据。'); return;
        }
        this.notice.hidden = true;
        setText(this.onlineValue, s.online); setText(this.todayValue, bytes(s.today));
        setText(this.monthValue, bytes(s.monthly));
        setText(this.monthNote, s.month_start && s.month_start.slice(-2) !== '01'
            ? '从 ' + s.month_start.slice(5).replace('-', ' 月 ') + ' 日起统计' : '每月 1 日归零');
        setText(this.timestamp, '每 2 秒更新 · ' + s.day + '（北京时间）');
        var seen = {}, inactive = 0, active = 0, lists = [this.onlineList, this.offlineList];
        s.devices.forEach(L.bind(function(d) {
            var m = d.mac; seen[m] = true; this.devices[m] = d;
            var c = this.cards[m] || (this.cards[m] = this.createCard(d));
            setText(c.name, d.name || d.hostname || '未命名设备');
            setText(c.address, d.ip || '尚未分配地址');
            setText(c.badge, d.blocked ? '已封禁' : d.online ? '在线' : '已离线');
            c.badge.className = 'f50-badge ' + (d.blocked ? 'is-blocked' : d.online ? 'is-online' : 'is-offline');
            c.root.classList.toggle('is-offline', !d.online);
            setText(c.today, bytes(d.today)); setText(c.total, bytes(d.total));
            setText(c.down, bytes(d.down_rate, true));setText(c.up, bytes(d.up_rate, true));
            c.protect.hidden = !d.protected;
            c.kick.disabled = !!d.protected || !d.online || !d.wireless || !!this.pending[m] || this.readonly;
            c.block.disabled = (d.protected && !d.blocked) || !!this.pending[m] || this.readonly;
            c.edit.disabled = this.readonly;
            setText(c.block, d.blocked ? '解除封禁' : '封禁');
            c.block.classList.toggle('is-unblock', !!d.blocked);
            c.kick.title = d.protected ? '当前管理设备已受到保护' : !d.wireless ? '只有在线无线设备可以踢下线' : '断开无线连接 10 秒';
            var target = d.online ? lists[0] : lists[1], position = d.online ? active++ : inactive++;
            if (target.children[position] !== c.root) target.insertBefore(c.root, target.children[position] || null);
        }, this));
        Object.keys(this.cards).forEach(L.bind(function(m) { if (!seen[m]) { this.cards[m].root.remove(); delete this.cards[m]; delete this.devices[m]; } }, this));
        this.empty.hidden = active > 0;this.offline.hidden = inactive === 0;
        setText(this.offlineTitle, '已离线与已封禁 · ' + inactive + ' 台');
        setText(this.scope, s.scope);
        var since = new Date(s.since * 1000).toLocaleDateString('zh-CN', { timeZone: 'Asia/Shanghai' });
        setText(this.persistence, '累计从 ' + since + ' 开始；重启保留，每 5 分钟保存，突然断电最多丢失最近 5 分钟。按北京时间，今日流量每天零点归零，当月流量每月 1 日零点归零。设备更换随机地址后会作为新设备统计。');
    },
    render: function(s) {
        this.cards = {};this.devices = {};this.pending = {};
        this.readonly = !L.hasViewPermission();
        this.onlineValue = E('strong'); this.todayValue = E('strong');
        this.monthValue = E('strong'); this.monthNote = E('small', { 'class': 'f50-period' });
        this.timestamp = E('span', { 'class': 'f50-subtle' });
        this.notice = E('div', { 'class': 'f50-notice', role: 'status', hidden: true });
        this.onlineList = E('div', { 'class': 'f50-grid' });this.offlineList = E('div', { 'class': 'f50-grid' });
        this.empty = E('div', { 'class': 'f50-empty', hidden: true }, '暂无在线设备，设备连接后会自动显示。');
        this.offlineTitle = E('summary');
        this.offline = E('details', { 'class': 'f50-offline', hidden: true }, [this.offlineTitle,this.offlineList]);
        this.scope = E('p');this.persistence = E('p');
        var root = E('div', { id: 'f50dm' }, [
            E('link', { rel: 'stylesheet', href: L.resource('view/f50devices/style.css') + '?v=0.2.0' }),
            E('header', { 'class': 'f50-header' }, [E('div', {}, [E('h2', {}, '设备管理'), E('p', { 'class': 'f50-subtle' }, '连接清晰可见，管理触手可及。')]),
                E('button', { 'class': 'btn f50-refresh', title: '刷新设备数据', click: L.bind(this.refresh, this) }, '↻ 刷新')]),
            E('section', { 'class': 'f50-overview', 'aria-label': '设备与流量概览' }, [
                E('div', { 'class': 'f50-overview-item f50-online' }, [E('span', {}, '当前在线设备'), E('div', {}, [this.onlineValue,E('small', {}, '台')])]),
                E('div', { 'class': 'f50-overview-item' }, [E('span', {}, '今日累计流量'), E('div', {}, this.todayValue)]),
                E('div', { 'class': 'f50-overview-item' }, [E('span', {}, '当月累计流量'), E('div', {}, this.monthValue), this.monthNote])
            ]),
            E('div', { 'class': 'f50-list-heading' }, [E('h3', {}, '我的设备'),this.timestamp]),
            this.notice,this.onlineList,this.empty,this.offline,
            E('details', { 'class': 'f50-explainer' }, [E('summary', {}, '统计范围与数据保存'),this.scope,this.persistence,
                E('p', {}, '首次启用从当前时刻开始计量，无法还原安装前流量。实时速度由真实字节增量计算。包含透明代理终端流量，不叠加代理隧道内部流量；单位按 1024 换算。计数器恢复时，首个采样周期不显示速度。'),
                E('p', {}, '封禁依据设备地址生效，修改或随机更换地址可能绕过封禁。管理设备受到后端保护；离线设备显示的是最后一次地址。')])
        ]);
        this.update(s);poll.add(L.bind(this.refresh,this),2);return root;
    }
});
