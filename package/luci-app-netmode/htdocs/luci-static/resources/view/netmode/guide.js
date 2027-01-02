'use strict';

'require view';
'require fs';
'require uci';
'require ui';

var SCRIPT = '/usr/bin/netmode';

/* 与 /usr/bin/netmode 保持一致：主路由用 OpenWrt 官方 192.168.1.1，
   旁路由本机地址不写死，由后端在上游网段挑空闲（优先 .10） */
var DEFAULT_LAN_ROUTER = '192.168.1.1';
/* 旁路由默认 DNS：阿里公共 DNS；可在旁路由参数页改成任意 IPv4（空格/逗号分隔多个） */
var DEFAULT_BYPASS_DNS = '223.5.5.5 223.6.6.6';

/* 视觉参照 iStoreOS 网络向导：居中大标题 + 三张彩色卡片（白色圆角图标方块 + 白色标题）
   卡片标题一律用自绘 class，不用主题的 h3（Argon 等主题会给 h3 浅色底，白字会消失） */
var CSS = [
	'.netmode-wizard{max-width:none}',
	'.netmode-wizard .cbi-page-actions{display:none}',
	'.netmode-hero{max-width:660px;margin:34px auto 0;text-align:center}',
	'.netmode-hero-title{font-size:22px;font-weight:600;line-height:1.4}',
	'.netmode-hero-sub{margin-top:9px;font-size:13px;line-height:1.65;opacity:.62}',
	'.netmode-grid{display:flex;flex-wrap:wrap;justify-content:center;gap:16px;margin:30px 0 22px}',
	'.netmode-card{width:218px;box-sizing:border-box;padding:22px 18px 20px;border-radius:12px;',
	'cursor:pointer;display:flex;flex-direction:column;align-items:center;gap:12px;',
	'background:rgba(127,127,127,.06);border:1px solid rgba(127,127,127,.16);',
	'box-shadow:0 1px 2px rgba(0,0,0,.03);text-align:center;',
	'transition:border-color .18s,box-shadow .18s,transform .18s}',
	'.netmode-card:hover{border-color:rgba(79,109,245,.5);box-shadow:0 6px 18px rgba(79,109,245,.12);',
	'transform:translateY(-2px)}',
	'.netmode-card:active{transform:translateY(0)}',
	'.netmode-ico{width:46px;height:46px;border-radius:11px;display:flex;align-items:center;',
	'justify-content:center}',
	'.netmode-ico svg{width:24px;height:24px}',
	'.netmode-acc-1 .netmode-ico{background:rgba(226,115,79,.13);color:#dd6b42}',
	'.netmode-acc-2 .netmode-ico{background:rgba(28,156,116,.13);color:#189c72}',
	'.netmode-acc-3 .netmode-ico{background:rgba(50,115,216,.13);color:#2f72d6}',
	'.netmode-card-title{font-size:14.5px;font-weight:600;line-height:1.4}',
	'.netmode-card-desc{font-size:12px;line-height:1.55;opacity:.55;min-height:2.5em}',
	'.netmode-foot{max-width:840px;margin:2px auto 0;text-align:center;font-size:12.5px;',
	'line-height:2;opacity:.6}',
	'.netmode-link{background:none;border:none;padding:0;margin:0;font-size:12.5px;',
	'color:#2f80ed;cursor:pointer}',
	'.netmode-link:hover{text-decoration:underline}',
	'.netmode-form{max-width:440px;margin:26px auto 0}',
	'.netmode-form .cbi-value{display:block;width:auto;padding:10px 0 0;margin:0}',
	'.netmode-form .cbi-value-title{float:none;width:auto;display:block;text-align:left;',
	'padding:0 0 5px;font-size:13px;opacity:.75}',
	'.netmode-form .cbi-value-field{display:block;margin:0}',
	'.netmode-form .cbi-value-field input{width:100%;box-sizing:border-box}',
	'.netmode-form .cbi-value-description{font-size:12px;opacity:.6;line-height:1.55;margin-top:4px}',
	'.netmode-btn{display:block;width:100%;box-sizing:border-box;margin:11px 0 0;padding:9px 0;',
	'border:none;border-radius:4px;color:#fff;font-size:14px;line-height:1.4;cursor:pointer}',
	'.netmode-btn-ok{background:#2f80ed}',
	'.netmode-btn-ok:hover{background:#1f6fd6}',
	'.netmode-btn-no{background:rgba(127,127,127,.1);color:inherit;',
	'border:1px solid rgba(127,127,127,.2)}',
	'.netmode-btn-no:hover{background:rgba(127,127,127,.18)}',
	'.netmode-statuswrap{max-width:560px;margin:38px auto 10px;padding-top:16px;',
	'border-top:1px solid rgba(127,127,127,.16)}',
	'.netmode-status{display:grid;grid-template-columns:max-content minmax(0,1fr);',
	'gap:6px 18px;font-size:12.5px;line-height:1.5;margin:0}',
	'.netmode-status dt{opacity:.5}',
	'.netmode-status dd{margin:0;word-break:break-word}',
	'.netmode-status-cap{margin:0 0 9px;font-size:11.5px;letter-spacing:.3px;opacity:.5}',
	'.netmode-done{max-width:520px;margin:36px auto 0;text-align:center}',
	'.netmode-ok{font-size:40px;line-height:1;color:#1f9d76;margin-bottom:12px}',
	'.netmode-pre{max-width:560px;margin:20px auto 0;background:rgba(127,127,127,.07);',
	'border-radius:6px;padding:10px 12px;white-space:pre-wrap;font-size:12px;line-height:1.6;',
	'text-align:left}',
	'.netmode-upg{max-width:660px;margin:22px auto 0;box-sizing:border-box;display:flex;align-items:center;',
	'gap:12px;padding:11px 14px;border-radius:10px;border:1px solid rgba(47,128,237,.35);',
	'background:rgba(47,128,237,.08);font-size:13px;line-height:1.5;text-align:left}',
	'.netmode-upg-text{flex:1 1 auto;min-width:0}',
	'.netmode-upg-btn{flex:0 0 auto;padding:6px 14px;border:none;border-radius:5px;background:#2f80ed;',
	'color:#fff;font-size:13px;cursor:pointer}',
	'.netmode-upg-btn:hover{background:#1f6fd6}',
	'.netmode-upg-btn[disabled]{opacity:.6;cursor:default}',
	'.netmode-upgset{max-width:660px;margin:26px auto 0;padding-top:16px;',
	'border-top:1px solid rgba(127,127,127,.16);font-size:13px;text-align:left}',
	'.netmode-upgset-title{font-size:11.5px;letter-spacing:.3px;opacity:.5;margin-bottom:10px}',
	'.netmode-upgset-row{display:flex;flex-wrap:wrap;gap:8px;align-items:center;margin-bottom:8px}',
	'.netmode-upgset-row>*{min-width:0;box-sizing:border-box}',
	'.netmode-upgset-row select{flex:1 1 260px;padding:5px 8px}',
	'.netmode-upgset-row input{flex:1 1 260px;padding:5px 8px}',
	'.netmode-btn-sm{display:inline-block;width:auto;margin:0;padding:6px 14px;',
	'font-size:13px;border-radius:5px}',
	'.netmode-upgset-hint{font-size:12px;line-height:1.6;opacity:.55}'
].join('');

var CARDS = [
	{ kind: 'pppoe', cls: 'netmode-acc-1', title: '宽带拨号连接',
	  sub: '光猫桥接，本机拨号上网',
	  icon: '<path d="M22 16.92v3a2 2 0 0 1-2.18 2 19.79 19.79 0 0 1-8.63-3.07 19.5 19.5 0 0 1-6-6 19.79 19.79 0 0 1-3.07-8.67A2 2 0 0 1 4.11 2h3a2 2 0 0 1 2 1.72c.127.96.361 1.903.7 2.81a2 2 0 0 1-.45 2.11L8.09 9.91a16 16 0 0 0 6 6l1.27-1.27a2 2 0 0 1 2.11-.45c.907.339 1.85.573 2.81.7A2 2 0 0 1 22 16.92z"/>' },
	{ kind: 'dhcp', cls: 'netmode-acc-2', title: '连接现有路由器',
	  sub: 'WAN 自动获取上级地址',
	  icon: '<rect x="2" y="14" width="20" height="8" rx="2"/><path d="M6.5 18h.01M10.5 18h.01M14.5 18h.01"/><path d="M12 14V4"/><path d="M9 7l3-3 3 3"/>' },
	{ kind: 'bypass', cls: 'netmode-acc-3', title: '配置为旁路由',
	  sub: '只做网关，自动挑空闲地址',
	  icon: '<circle cx="12" cy="5" r="2.4"/><circle cx="5" cy="19" r="2.4"/><circle cx="19" cy="19" r="2.4"/><path d="M12 7.4v3.8"/><path d="M6.8 16.7 11 11.2"/><path d="M17.2 16.7 13 11.2"/>' }
];

function run(args) {
	return fs.exec(SCRIPT, args).then(function(res) {
		var out = ((res && res.stdout) || '').trim();
		if (res && typeof res.code === 'number' && res.code !== 0)
			throw new Error(((res && res.stderr) || '').trim() || out || ('netmode 退出码 ' + res.code));
		return out;
	});
}

function ipv4ok(s) {
	var m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(s || '');
	/* 拒绝前导零：192.168.1.010 在 netifd 里会失败或被当八进制 */
	return !!(m && [ m[1], m[2], m[3], m[4] ].every(function(x) {
		var n = +x;
		return n >= 0 && n <= 255 && String(n) === x;
	}));
}

/* 主机地址：排除 0/255 末段、环回等（与后端 is_host_ipv4 大致对齐） */
function hostIpv4ok(s) {
	if (!ipv4ok(s)) return false;
	if (s === '0.0.0.0' || s === '255.255.255.255') return false;
	if (s.indexOf('127.') === 0) return false;
	var parts = s.split('.');
	var last = +parts[3];
	if (last < 1 || last > 254) return false;
	var first = +parts[0];
	if (first >= 224 && first <= 239) return false;
	return true;
}

/* 掩码 → 前缀位；非连续掩码返回 -1（交给后端报错，前端不拦） */
function maskPrefix(m) {
	var parts = (m || '').split('.'), val = 0;
	if (parts.length !== 4) return -1;
	for (var i = 0; i < 4; i++) {
		if (!/^\d+$/.test(parts[i]) || +parts[i] > 255) return -1;
		val = val * 256 + (+parts[i]);
	}
	for (var k = 0; k <= 32; k++)
		if (val === 4294967295 - (Math.pow(2, 32 - k) - 1)) return k;
	return -1;
}

function ipToInt(s) {
	var p = (s || '').split('.'), v = 0;
	for (var i = 0; i < 4; i++) v = v * 256 + (+p[i]);
	return v;
}

function sameSubnet(a, b, mask) {
	var prefix = maskPrefix(mask);
	if (prefix < 0) return true;
	var base = Math.pow(2, 32 - prefix);
	return Math.floor(ipToInt(a) / base) === Math.floor(ipToInt(b) / base);
}

/* uci 的 option 可能读成数组、也可能带 /前缀（如 192.168.1.1/24），统一成纯字符串 */
function ustr(v) {
	if (Array.isArray(v)) v = v.length ? v[0] : '';
	return (v == null) ? '' : String(v).trim();
}

/* uci list（如 network.lan.dns）可能读成数组，拼成空格分隔字符串 */
function uliststr(v) {
	if (Array.isArray(v)) return v.join(' ').trim();
	return ustr(v);
}

function dnsList(s) {
	return String(s || '').replace(/,/g, ' ').trim().split(/\s+/).filter(function(x) { return !!x; });
}

function prefixToMask(n) {
	n = parseInt(n, 10);
	if (!(n >= 0 && n <= 32)) return '';
	var out = [];
	for (var i = 0; i < 4; i++) {
		var bits = Math.min(8, Math.max(0, n - i * 8));
		out.push(String(256 - Math.pow(2, 8 - bits)));
	}
	return out.join('.');
}

function notify(msg, type) {
	ui.addNotification(null, E('p', {}, msg), type || 'info');
}

function field(label, input, desc) {
	var kids = [ input ];
	if (desc)
		kids.push(E('div', { 'class': 'cbi-value-description' }, desc));
	return E('div', { 'class': 'cbi-value' }, [
		E('label', { 'class': 'cbi-value-title' }, label),
		E('div', { 'class': 'cbi-value-field' }, kids)
	]);
}

function textInput(value, placeholder) {
	return E('input', {
		'type': 'text', 'class': 'cbi-input-text', 'value': value || '',
		'placeholder': placeholder || ''
	});
}

/* 内联 SVG 图标：E() 只能建 HTML 元素，SVG 必须走 createElementNS */
function svgIcon(paths) {
	var ns = 'http://www.w3.org/2000/svg';
	var s = document.createElementNS(ns, 'svg');
	s.setAttribute('viewBox', '0 0 24 24');
	s.setAttribute('fill', 'none');
	s.setAttribute('stroke', 'currentColor');
	s.setAttribute('stroke-width', '1.8');
	s.setAttribute('stroke-linecap', 'round');
	s.setAttribute('stroke-linejoin', 'round');
	s.innerHTML = paths;
	return s;
}

/* 把 netmode status 的 "键 : 值" 纯文本拆成表格用的行列；
   ====== 标题 ====== 那行单独当小标题，其余按首个冒号切分 */
function parseStatus(txt) {
	var cap = '', rows = [];
	(txt || '').split('\n').forEach(function(raw) {
		var line = raw.replace(/\s+$/, '');
		if (!line.trim()) return;

		var head = /^=+\s*(.*?)\s*=+$/.exec(line);
		if (head) { cap = head[1]; return; }

		var i = line.indexOf(':');
		if (i < 0) rows.push([ '', line.trim() ]);
		else rows.push([ line.slice(0, i).trim(), line.slice(i + 1).trim() ]);
	});
	return { cap: cap, rows: rows };
}

/* 每日检查的结论文件（/etc/h28k-upgrade.status）是 key=value 行 */
function parseKv(txt) {
	var o = {};
	(txt || '').split('\n').forEach(function(line) {
		var i = line.indexOf('=');
		if (i > 0) o[line.slice(0, i).trim()] = line.slice(i + 1).trim();
	});
	return o;
}

/* 只有 state=update-available 且 remote 确实不同于 last 才算有新固件，其余返回 null */
function parseUpgrade(txt) {
	var o = parseKv(txt);
	if (o.state !== 'update-available' || !o.remote || o.remote === o.last)
		return null;
	return o;
}

/* 2027-01-01T12:26:27Z -> 2027-01-01 12:26 UTC */
function fmtChecked(s) {
	return (s || '').replace('T', ' ').replace('Z', ' UTC');
}

function statusBlock(txt) {
	var st = parseStatus(txt);
	var wrap = E('div', { 'class': 'netmode-statuswrap' });

	if (st.cap)
		wrap.appendChild(E('div', { 'class': 'netmode-status-cap' }, st.cap));

	if (!st.rows.length) {
		wrap.appendChild(E('div', { 'class': 'netmode-status-cap' }, _('读取状态失败')));
		return wrap;
	}

	var grid = E('div', { 'class': 'netmode-status' });
	st.rows.forEach(function(r) {
		if (!r[0]) {
			grid.appendChild(E('dt', {}, ''));
			grid.appendChild(E('dd', { 'style': 'grid-column:1 / -1;opacity:.6' }, r[1]));
			return;
		}
		grid.appendChild(E('dt', {}, r[0]));
		grid.appendChild(E('dd', { 'style': r[1] ? '' : 'opacity:.4' }, r[1] || '未设置'));
	});
	wrap.appendChild(grid);
	return wrap;
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('netmode').catch(function() { return null; }),
			uci.load('network'),
			uci.load('dhcp'),
			run([ 'status' ]).catch(function(err) { return err.message || String(err); }),
			run([ 'detect' ]).catch(function() { return ''; }),
			fs.read('/etc/h28k-upgrade.status').catch(function() { return ''; }),
			uci.load('h28k-upgrade').catch(function() { return null; }),
			/* 只有带 fw-upgrade.sh 的 H28K 固件才有升级/代理设置；独立 apk 装到别的设备上不显示 */
			fs.stat('/usr/bin/fw-upgrade.sh').then(function() { return true; }).catch(function() { return false; })
		]);
	},

	render: function(res) {
		this.status = ustr(res[3]);
		this.detect = ustr(res[4]);
		this.upgrade = parseUpgrade(ustr(res[5]));
		this.upgradeInfo = parseKv(ustr(res[5]));
		/* GitHub 加速前缀（ghproxy 类）：off | 预设名 | custom（custom 用 mirror_url） */
		this.mirrorMode = ustr(uci.get('h28k-upgrade', 'main', 'mirror')) || 'off';
		this.mirrorUrl = ustr(uci.get('h28k-upgrade', 'main', 'mirror_url')) || '';
		this.hasUpgrade = (res[7] === true);
		this.mode = ustr(uci.get('netmode', 'mode', 'mode')) || 'router';
		this.upstream = ustr(uci.get('netmode', 'mode', 'upstream')) || this.detect;
		this.lanDns = dnsList(uliststr(uci.get('network', 'lan', 'dns'))).join(' ');

		var lanParts = ustr(uci.get('network', 'lan', 'ipaddr')).split('/');
		this.lanip = lanParts[0] || DEFAULT_LAN_ROUTER;
		this.lanMask = ustr(uci.get('network', 'lan', 'netmask')) ||
			prefixToMask(lanParts[1]) || '255.255.255.0';

		this.wanDev = ustr(uci.get('network', 'wan', 'device')) ||
			ustr(uci.get('network', 'wan', 'ifname')) || 'WAN';
		this.lastOut = '';

		/* 旁路由参数页预填：已是旁路由则保留现址，否则留空由后端挑空闲 */
		this.bypassLanDefault = (this.mode === 'bypass' && this.lanip)
			? this.lanip
			: '';
		/* DNS：已是旁路由且配过就保留现值，否则默认阿里 DNS（223.5.5.5 / 223.6.6.6） */
		this.bypassDnsDefault = (this.mode === 'bypass' && this.lanDns)
			? this.lanDns
			: DEFAULT_BYPASS_DNS;
		/* 主路由参数页预填：默认 .1；已在主路由则保留现址 */
		this.routerLanDefault = (this.mode === 'router' && this.lanip)
			? this.lanip
			: DEFAULT_LAN_ROUTER;

		/* 不带 cbi-map：否则 LuCI 会在页尾塞一条"保存并应用 / 保存 / 重置"按钮条 */
		var root = E('div', { 'class': 'netmode-wizard' });
		this.root = root;
		this.paint('welcome');
		return root;
	},

	paint: function(step, kind) {
		var root = this.root;
		while (root.firstChild)
			root.removeChild(root.firstChild);
		root.appendChild(E('style', {}, CSS));
		if (step == 'welcome')
			root.appendChild(this.viewWelcome());
		else if (step == 'params')
			root.appendChild(this.viewParams(kind));
		else
			root.appendChild(this.viewDone(kind));
	},

	hero: function(title, sub) {
		return E('div', { 'class': 'netmode-hero' }, [
			E('div', { 'class': 'netmode-hero-title' }, title),
			sub ? E('div', { 'class': 'netmode-hero-sub' }, sub) : ''
		]);
	},

	/* 每日检查（cron 里的 fw-upgrade.sh --check）发现新构建时显示的横幅。
	   只提示，不自动刷；点「立即升级」才下载 + 校验 + sysupgrade（人在跟前才点）。 */
	upgradeBanner: function() {
		var self = this, u = this.upgrade;
		if (!u) return null;

		var btn = E('button', {
			'class': 'netmode-upg-btn',
			'click': ui.createHandlerFn(self, function() {
				if (!confirm(_('下载并刷入新固件？设备会重启，网络中断约 1–2 分钟，期间不要断电。')))
					return;
				btn.disabled = true;
				notify(_('正在下载并校验固件，请稍候…'));
				return fs.exec('/usr/bin/fw-upgrade.sh', u.variant ? [ u.variant ] : []).then(function(res) {
					var out = ((res && res.stdout) || '').trim(),
					    err = ((res && res.stderr) || '').trim();
					if (res && typeof res.code === 'number' && res.code !== 0) {
						btn.disabled = false;
						notify(_('升级未执行：') + (err || out || ('退出码 ' + res.code)), 'warning');
						return;
					}
					notify(_('固件已写入，设备将在重启后生效（约 1–2 分钟），之后刷新页面。'), 'info');
				}).catch(function() {
					/* 刷写成功会重启，连接先断属正常 */
					notify(_('固件已写入，设备正在重启（约 1–2 分钟），之后刷新页面。'), 'info');
				});
			})
		}, _('立即升级'));

		var line = _('有新固件可升级') +
			(u.built ? ' · ' + _('构建于') + ' ' + u.built : '') +
			(u.variant ? ' · ' + u.variant + (u.layout ? ' / ' + u.layout : '') : '');

		return E('div', { 'class': 'netmode-upg' }, [
			E('div', { 'class': 'netmode-upg-text' }, line),
			btn
		]);
	},

	/* 固件更新设置（照 OpenClash 的更新设置：常用加速地址列表 + 自定义前缀）。
	   只决定 fw-upgrade.sh 从 GitHub 下载时走哪个加速前缀；不走加速就直连 github.com，
	   加速站不通会自动回退直连。 */
	upgradeSettings: function() {
		var self = this;

		var sel = E('select', { 'class': 'cbi-input-select' });
		[
			[ 'off', _('不使用加速（直连 GitHub）') ],
			[ 'gh-proxy', _('常用：gh-proxy.com') ],
			[ 'ghproxy-net', _('常用：ghproxy.net') ],
			[ 'gh-proxy-org', _('常用：gh-proxy.org') ],
			[ 'custom', _('自定义加速前缀') ]
		].forEach(function(o) {
			var opt = E('option', { 'value': o[0] }, o[1]);
			if (o[0] === self.mirrorMode) opt.selected = true;
			sel.appendChild(opt);
		});

		var url = textInput(self.mirrorUrl, 'https://gh-proxy.com');
		var rowUrl = E('div', { 'class': 'netmode-upgset-row' }, [ url ]);
		var sync = function() { rowUrl.style.display = (sel.value === 'custom') ? '' : 'none'; };
		sel.addEventListener('change', sync);
		sync();

		var btnSave = E('button', {
			'class': 'netmode-btn netmode-btn-ok netmode-btn-sm',
			'click': ui.createHandlerFn(self, function() {
				var mode = sel.value, u = (url.value || '').trim();
				if (mode === 'custom' && !/^https?:\/\/[^\s\/]+$/i.test(u)) {
					notify(_('加速前缀要写成 https://域名 的形式，例如 https://gh-proxy.com'), 'error');
					return;
				}
				uci.set('h28k-upgrade', 'main', 'mirror', mode);
				uci.set('h28k-upgrade', 'main', 'mirror_url', mode === 'custom' ? u.replace(/\/+$/, '') : '');
				return uci.save().then(function() { return uci.apply(); }).then(function() {
					self.mirrorMode = mode;
					self.mirrorUrl = mode === 'custom' ? u : self.mirrorUrl;
					notify(_('已保存固件更新设置'), 'info');
				}).catch(function(err) {
					notify(_('保存失败：') + ((err && err.message) || err), 'error');
				});
			})
		}, _('保存'));

		var btnCheck = E('button', {
			'class': 'netmode-btn netmode-btn-no netmode-btn-sm',
			'click': ui.createHandlerFn(self, function() {
				btnCheck.disabled = true;
				notify(_('正在检查新固件…'));
				return fs.exec('/usr/bin/fw-upgrade.sh', [ '--check' ]).then(function(res) {
					if (res && typeof res.code === 'number' && res.code !== 0)
						throw new Error(((res && res.stderr) || '').trim() || ('退出码 ' + res.code));
					return fs.read('/etc/h28k-upgrade.status').catch(function() { return ''; });
				}).then(function(txt) {
					self.upgrade = parseUpgrade(ustr(txt));
					self.upgradeInfo = parseKv(ustr(txt));
					self.paint('welcome');
					notify(self.upgrade ? _('发现新固件，已在顶部提示') : _('当前已是最新构建'), 'info');
				}).catch(function(err) {
					btnCheck.disabled = false;
					notify(_('检查失败：') + ((err && err.message) || err), 'warning');
				});
			})
		}, _('立即检查'));

		var info = self.upgradeInfo || {};
		var last = info.checked
			? fmtChecked(info.checked) + ' · ' + (self.upgrade ? _('有新构建') : _('已是最新'))
			: _('尚未检查');

		return E('div', { 'class': 'netmode-upgset' }, [
			E('div', { 'class': 'netmode-upgset-title' }, _('固件更新设置')),
			E('div', { 'class': 'netmode-upgset-row' }, [ sel ]),
			rowUrl,
			E('div', { 'class': 'netmode-upgset-row' }, [ btnSave, btnCheck ]),
			E('div', { 'class': 'netmode-upgset-hint' },
				_('加速只用于 fw-upgrade.sh 下载 GitHub 上的固件（前缀拼在原地址前，加速站不通自动回退直连）。') +
				' ' + _('每日 04:15 自动检查一次，有新版只在顶部提示，点「立即升级」才下载刷入。') +
				' ' + _('上次检查：') + last)
		]);
	},

	viewWelcome: function() {
		var self = this;
		var grid = E('div', { 'class': 'netmode-grid' });

		CARDS.forEach(function(c) {
			grid.appendChild(E('div', {
				'class': 'netmode-card ' + c.cls,
				'click': function() { self.paint('params', c.kind); }
			}, [
				E('div', { 'class': 'netmode-ico' }, [ svgIcon(c.icon) ]),
				E('div', { 'class': 'netmode-card-title' }, _(c.title)),
				E('div', { 'class': 'netmode-card-desc' }, _(c.sub))
			]));
		});

		var foot = E('div', { 'class': 'netmode-foot' });
		foot.appendChild(E('div', {},
			_('不确定选哪个：光猫要拨号选第 1 项；已有主路由、这台当二级路由选第 2 项；只想当网关、DHCP 仍由主路由发，选第 3 项。')));
		foot.appendChild(E('div', {}, [
			E('span', {}, _('不想手动选？') + ' '),
			E('button', {
				'class': 'netmode-link',
				'click': ui.createHandlerFn(self, function() {
					if (!confirm(_('自动探测并适配当前网络？期间网络会短暂中断。')))
						return;
					notify(_('正在探测并适配…'));
					return run([ '--yes', 'auto' ]).then(function(out) {
						out = out || '';
						notify(out || _('已完成'), 'info');
						/* 地址换了就必须让用户去新地址，不能直接 reload（会连不上） */
						var m = /→\s*([0-9.]+)/.exec(out);
						var old = /本机地址\s*:\s*([0-9.]+)/.exec(out);
						if (m && old && m[1] !== old[1])
							notify(_('本机地址已改为 ') + m[1] + _('，请用新地址打开后台'), 'warning');
						else
							window.setTimeout(function() { location.reload(); }, 3000);
					}).catch(function(err) {
						notify(_('自动适配未执行：') + (err.message || err), 'warning');
					});
				})
			}, _('自动检测并适配'))
		]));

		return E('div', {}, [
			self.hero(_('欢迎使用网络配置向导'),
				_('选择一种联网方式开始') + ' · ' +
				_('当前：') + (self.mode == 'bypass' ? _('旁路由') : _('主路由')) +
				'，LAN ' + self.lanip),
			self.upgradeBanner() || '',
			grid,
			foot,
			statusBlock(self.status),
			self.hasUpgrade ? self.upgradeSettings() : ''
		]);
	},

	viewParams: function(kind) {
		var self = this;
		var body = [], argsHint, subTitle;

		if (kind == 'bypass') {
			var upInput = textInput(self.upstream || self.detect || '', _('主路由 LAN IP，如 192.168.1.1'));
			var ipInput = textInput(self.bypassLanDefault, _('留空＝自动挑空闲（优先 .10）'));
			var dnsInput = textInput(self.bypassDnsDefault, DEFAULT_BYPASS_DNS);

			body.push(field(_('主路由地址'), upInput,
				_('主路由的 LAN IP。旁路由模式下，本机网关指向它。')));
			body.push(field(_('本机地址'), ipInput,
				_('留空即可：会在主路由网段里挑一个没人用的地址（优先 .10，退 .20/.30…）。')));
			body.push(field(_('DNS 服务器'), dnsInput,
				_('默认阿里 DNS（223.5.5.5 / 223.6.6.6），可改为自定义 DNS；多个用空格或逗号分隔。')));

			subTitle = _('填写主路由地址，本机地址可留空自动挑');
			argsHint = _('应用后：本机 DHCP 关闭，WAN 禁用，LAN 开启 masq（回程经本机）。') +
				_('请在主路由 DHCP 里把网关/DNS 改成这台机器的地址，或只改需要走它的终端。');

			self._apply = function() {
				var up = (upInput.value || '').trim(),
				    ip = (ipInput.value || '').trim(),
				    dnsRaw = (dnsInput.value || '').trim() || DEFAULT_BYPASS_DNS,
				    dnsArr = dnsList(dnsRaw);

				if (!hostIpv4ok(up)) { notify(_('主路由地址不是可用的 IPv4'), 'error'); return; }
				if (ip) {
					if (!hostIpv4ok(ip)) { notify(_('本机地址不是可用的 IPv4'), 'error'); return; }
					if (up === ip) { notify(_('主路由地址不能与本机相同'), 'error'); return; }
					if (!sameSubnet(up, ip, self.lanMask)) {
						notify(_('主路由与本机地址不在同一网段（掩码 ') + self.lanMask + _('），旁路由不能这样接'), 'error');
						return;
					}
				}
				if (!dnsArr.length || !dnsArr.every(hostIpv4ok)) {
					notify(_('DNS 服务器不是可用的 IPv4（可填多个，用空格或逗号分隔）'), 'error');
					return;
				}
				var dns = dnsArr.join(' ');
				if (!confirm(_('将把本机配为旁路由（本机 ') + (ip || _('自动挑空闲')) +
				    _('，上游 ') + up + _('，DNS ') + dns + _('），继续？'))) return;

				/* 本机地址留空时用 '-' 占位，确保 DNS 作为第 4 个参数稳定传给后端 */
				return self.apply([ 'setup', 'bypass', up, ip || '-', dns ], kind, true);
			};
		} else if (kind == 'dhcp') {
			var dIp = textInput(self.routerLanDefault, DEFAULT_LAN_ROUTER);

			body.push(field(_('本机地址'), dIp,
				_('本机 LAN 地址，默认 ') + DEFAULT_LAN_ROUTER + _('。')));

			subTitle = _('WAN 口从上级自动获取地址');
			argsHint = _('WAN 口（') + self.wanDev +
				_('）从上级自动获取 IP，本机开 DHCP 与 NAT（LAN masq=0，WAN masq=1）。') +
				_('上级路由 LAN 网段不要和本机冲突。');

			self._apply = function() {
				var ip = (dIp.value || '').trim() || DEFAULT_LAN_ROUTER;
				if (!hostIpv4ok(ip)) { notify(_('本机地址不是可用的 IPv4'), 'error'); return; }
				if (!confirm(_('将本机设为主路由（WAN 自动获取 + DHCP/NAT，LAN ') + ip + _('），继续？'))) return;
				return self.apply([ 'setup', 'dhcp', ip ], kind, ip !== self.lanip);
			};
		} else {
			/* pppoe */
			var userInput = textInput('', _('宽带账号'));
			var passInput = E('input', {
				'type': 'password', 'class': 'cbi-input-text',
				'placeholder': _('宽带密码')
			});
			var pIp = textInput(self.routerLanDefault, DEFAULT_LAN_ROUTER);

			body.push(field(_('宽带账号'), userInput));
			body.push(field(_('宽带密码'), passInput));
			body.push(field(_('本机地址'), pIp,
				_('本机 LAN 地址，默认 ') + DEFAULT_LAN_ROUTER + _('。')));

			subTitle = _('请输入宽带账号和密码');
			argsHint = _('光猫桥接时选这个：WAN（') + self.wanDev +
				_('）PPPoE 拨号，本机开 DHCP 与 NAT。');

			self._apply = function() {
				var u = (userInput.value || '').trim(),
				    p = passInput.value || '',
				    ip = (pIp.value || '').trim() || DEFAULT_LAN_ROUTER;

				if (!u || !p) { notify(_('宽带账号和密码都要填'), 'error'); return; }
				if (!hostIpv4ok(ip)) { notify(_('本机地址不是可用的 IPv4'), 'error'); return; }
				if (!confirm(_('将用账号 ') + u + _(' 拨号（LAN ') + ip + _('），继续？'))) return;
				return self.apply([ 'setup', 'pppoe', u, p, ip ], kind, ip !== self.lanip);
			};
		}

		var btnApply = E('button', {
			'class': 'netmode-btn netmode-btn-ok',
			'click': ui.createHandlerFn(self, function() { return self._apply(); })
		}, _('应用并继续'));

		var btnBack = E('button', {
			'class': 'netmode-btn netmode-btn-no',
			'click': function() { self.paint('welcome'); }
		}, _('上一步'));

		return E('div', {}, [
			self.hero(_(CARDS.filter(function(c) { return c.kind == kind; })[0].title), subTitle),
			E('div', { 'class': 'netmode-form' }, [
				E('div', { 'class': 'cbi-section-node' }, body),
				btnApply,
				btnBack,
				E('div', { 'class': 'netmode-foot', 'style': 'margin-top:16px;text-align:left' }, argsHint)
			])
		]);
	},

	apply: function(args, kind, ipChanged) {
		var self = this;
		var oldLanip = self.lanip;
		notify(_('正在应用，网络会短暂中断…'));

		return run(args).then(function(out) {
			self.lastOut = out || _('已应用');

			/* 从参数/输出里取出最终本机 IP（地址是后端自动挑的时候只能看输出） */
			if (kind === 'bypass') {
				var m = /已挑空闲地址\s*([0-9.]+)/.exec(out || '') ||
				        /本机地址\s*:\s*([0-9.]+)/.exec(out || '');
				self.lanip = (args[3] && args[3] !== '-') ? args[3] : ((m ? m[1] : '') || self.lanip);
				self.lanDns = args[4] || self.lanDns;
			}
			else if (kind === 'dhcp')
				self.lanip = args[2] || DEFAULT_LAN_ROUTER;
			else if (kind === 'pppoe')
				self.lanip = args[4] || DEFAULT_LAN_ROUTER;

			self.mode = (kind == 'bypass') ? 'bypass' : 'router';
			self.paint('done', kind);

			if (ipChanged && self.lanip && self.lanip !== oldLanip) {
				notify(_('本机地址已改变，请用新地址重新访问'), 'warning');
				window.setTimeout(function() {
					var proto = (location.protocol === 'https:') ? 'https://' : 'http://',
					    port = location.port ? (':' + location.port) : '';
					location.href = proto + self.lanip + port + '/';
				}, 6000);
			}
		}).catch(function(err) {
			/* 切换瞬间 RPC 可能先断，实际配置可能已生效 */
			var msg = _('应用失败：') + (err.message || err);
			if (ipChanged)
				msg += _('（若网络已完成切换，请直接用新地址访问）');
			notify(msg, 'error');
		});
	},

	viewDone: function(kind) {
		var self = this;
		var title = (kind == 'bypass') ? _('已切换为旁路由') : _('已配置为主路由');
		var next;

		if (kind == 'bypass') {
			next = _('下一步：在主路由的 DHCP 设置里，把下发的「网关」和「DNS」改成 ') +
				self.lanip +
				_('（或只改需要走这台设备的终端）。本机上游 DNS：') +
				(self.lanDns || DEFAULT_BYPASS_DNS) +
				_('。防火墙已设 LAN masq，回程经本机。');
		} else {
			next = _('下一步：把光猫/上级设备的网线接在 WAN 口（') + self.wanDev +
				_('），终端连 LAN 口即可上网。');
		}

		var btnHome = E('button', {
			'class': 'netmode-btn netmode-btn-ok',
			'click': function() { location.href = '/'; }
		}, _('进入后台'));

		var btnAgain = E('button', {
			'class': 'netmode-btn netmode-btn-no',
			'click': function() { self.paint('welcome'); }
		}, _('再配置一次'));

		return E('div', {}, [
			self.hero(_('配置完成'), _('本机地址：') + self.lanip),
			E('div', { 'class': 'netmode-done' }, [
				E('div', { 'class': 'netmode-ok' }, '✓'),
				E('div', { 'class': 'netmode-hero-title' }, title)
			]),
			E('div', { 'class': 'netmode-pre' }, self.lastOut),
			E('div', { 'class': 'netmode-form' }, [
				E('div', { 'class': 'netmode-foot', 'style': 'text-align:left;margin:0 0 4px' }, next),
				btnHome,
				btnAgain
			])
		]);
	},

	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
