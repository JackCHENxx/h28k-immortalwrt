'use strict';

'require view';
'require fs';
'require uci';
'require ui';

var SCRIPT = '/usr/bin/netmode';

/* 与 /usr/bin/netmode 保持一致：主路由用 OpenWrt 官方 192.168.1.1，
   旁路由本机地址不写死，由后端在上游网段挑空闲（优先 .10） */
var DEFAULT_LAN_ROUTER = '192.168.1.1';

var CSS = [
	'.netmode-wizard .netmode-grid{display:flex;gap:16px;flex-wrap:wrap;margin:18px 0}',
	'.netmode-card{flex:1 1 210px;min-width:200px;border-radius:10px;padding:22px 18px;color:#fff;cursor:pointer;',
	'box-shadow:0 2px 8px rgba(0,0,0,.14);transition:transform .15s ease}',
	'.netmode-card:hover{transform:translateY(-2px)}',
	'.netmode-card h3{margin:0 0 8px;color:#fff;font-size:17px;font-weight:600}',
	'.netmode-card p{margin:0;color:#fff;opacity:.92;font-size:13px;line-height:1.55}',
	'.netmode-red{background:#e15b64}.netmode-green{background:#37b37a}.netmode-blue{background:#2f80ed}',
	'.netmode-steps{display:flex;gap:8px;margin:10px 0 22px;font-size:13px;flex-wrap:wrap}',
	'.netmode-step{padding:4px 12px;border-radius:14px;background:#eceff3;color:#66707d}',
	'.netmode-step.on{background:#2f80ed;color:#fff}',
	'.netmode-note{background:#fff8e1;border-left:4px solid #f0b400;padding:10px 12px;border-radius:4px;',
	'margin:14px 0;font-size:13px;line-height:1.6}',
	'.netmode-done{text-align:center;padding:24px 0}',
	'.netmode-ok{font-size:46px;line-height:1;color:#37b37a;margin-bottom:10px}',
	'.netmode-pre{background:#f6f8fa;border:1px solid #e3e8ee;border-radius:6px;padding:10px;',
	'margin:14px 0;white-space:pre-wrap;font-size:13px;line-height:1.6;text-align:left}',
	'.netmode-actions{display:flex;gap:10px;margin-top:18px;flex-wrap:wrap}'
].join('');

var CARDS = [
	{ kind: 'pppoe', cls: 'netmode-red', title: '宽带拨号连接',
	  desc: '用宽带账号密码拨号，本机做主路由（默认 LAN ' + DEFAULT_LAN_ROUTER + '，NAT + DHCP）' },
	{ kind: 'dhcp', cls: 'netmode-green', title: '连接现有路由器',
	  desc: 'WAN 口自动获取 IP，本机做主路由（默认 LAN ' + DEFAULT_LAN_ROUTER + '，NAT + DHCP）' },
	{ kind: 'bypass', cls: 'netmode-blue', title: '配置为旁路由',
	  desc: '本机地址在上游网段自动挑空闲（优先 .10），关 DHCP，网关/DNS 指主路由，LAN 做 NAT 借道' }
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
		'placeholder': placeholder || '', 'style': 'width:16em'
	});
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('netmode').catch(function() { return null; }),
			uci.load('network'),
			uci.load('dhcp'),
			run([ 'status' ]).catch(function(err) { return err.message || String(err); }),
			run([ 'detect' ]).catch(function() { return ''; })
		]);
	},

	render: function(res) {
		this.status = res[3] || '';
		this.detect = (res[4] || '').trim();
		this.mode = uci.get('netmode', 'mode', 'mode') || 'router';
		this.upstream = uci.get('netmode', 'mode', 'upstream') || this.detect || '';
		this.lanip = uci.get('network', 'lan', 'ipaddr') || DEFAULT_LAN_ROUTER;
		this.lanMask = uci.get('network', 'lan', 'netmask') || '255.255.255.0';
		this.wanDev = uci.get('network', 'wan', 'device') ||
			uci.get('network', 'wan', 'ifname') || 'WAN';
		this.lastOut = '';

		/* 旁路由参数页预填：已是旁路由则保留现址，否则留空由后端挑空闲 */
		this.bypassLanDefault = (this.mode === 'bypass' && this.lanip)
			? this.lanip
			: '';
		/* 主路由参数页预填：默认 .1；已在主路由则保留现址 */
		this.routerLanDefault = (this.mode === 'router' && this.lanip)
			? this.lanip
			: DEFAULT_LAN_ROUTER;

		var root = E('div', { 'class': 'cbi-map netmode-wizard' });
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

	stepsBar: function(active) {
		var names = [ '1 选择联网方式', '2 填写参数', '3 完成' ];
		var bar = E('div', { 'class': 'netmode-steps' });
		for (var i = 0; i < names.length; i++)
			bar.appendChild(E('span', {
				'class': 'netmode-step' + (i + 1 == active ? ' on' : '')
			}, _(names[i])));
		return bar;
	},

	viewWelcome: function() {
		var self = this;
		var grid = E('div', { 'class': 'netmode-grid' });

		CARDS.forEach(function(c) {
			grid.appendChild(E('div', {
				'class': 'netmode-card ' + c.cls,
				'click': function() { self.paint('params', c.kind); }
			}, [
				E('h3', {}, _(c.title)),
				E('p', {}, _(c.desc))
			]));
		});

		return E('div', {}, [
			E('h2', {}, _('欢迎使用网络配置向导')),
			E('div', { 'class': 'cbi-map-descr' },
				_('选择一种联网方式开始。当前：') +
				(self.mode == 'bypass' ? _('旁路由') : _('主路由')) +
				'，LAN ' + self.lanip),
			grid,
			E('div', { 'class': 'netmode-note' },
				_('不确定选哪个：光猫要拨号用「宽带拨号」；已有主路由、这台当二级路由用「连接现有路由器」；') +
				_('想让这台专门做网关/代理、由主路由发 DHCP，用「旁路由」（本机地址会自动挑空闲）。')),
			E('h3', {}, _('懒得选？让脚本自己判断')),
			E('div', { 'class': 'netmode-note' },
				_('会看：WAN 口有没有插线、LAN 口上有没有别的主路由在发 DHCP。') +
				_('WAN 口插线就按主路由配，没插线但探测到主路由就按旁路由配；') +
				_('判断不了就一个字节都不改。改完会自检，不通自动回滚。')),
			E('div', { 'class': 'netmode-actions' }, [
				E('button', {
					'class': 'cbi-button cbi-button-action',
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
				}, _('自动适配当前网络'))
			]),
			E('h3', {}, _('当前状态')),
			E('div', { 'class': 'netmode-pre' }, self.status)
		]);
	},

	viewParams: function(kind) {
		var self = this;
		var body = [], argsHint;

		if (kind == 'bypass') {
			var upInput = textInput(self.upstream || self.detect || '', _('主路由 LAN IP，如 192.168.1.1'));
			var ipInput = textInput(self.bypassLanDefault, _('留空＝自动挑空闲（优先 .10）'));

			body.push(field(_('主路由地址'), upInput,
				_('主路由的 LAN IP。旁路由模式下，本机网关与 DNS 都指向它。')));
			body.push(field(_('本机地址'), ipInput,
				_('留空即可：会在主路由网段里挑一个没人用的地址（优先 .10，退 .20/.30…）。')));

			argsHint = _('应用后：本机 DHCP 关闭，WAN 禁用，LAN 开启 masq（回程经本机）。') +
				_('请在主路由 DHCP 里把网关/DNS 改成这台机器的地址，或只改需要走它的终端。');

			self._apply = function() {
				var up = (upInput.value || '').trim(),
				    ip = (ipInput.value || '').trim();

				if (!hostIpv4ok(up)) { notify(_('主路由地址不是可用的 IPv4'), 'error'); return; }
				if (ip) {
					if (!hostIpv4ok(ip)) { notify(_('本机地址不是可用的 IPv4'), 'error'); return; }
					if (up === ip) { notify(_('主路由地址不能与本机相同'), 'error'); return; }
					if (!sameSubnet(up, ip, self.lanMask)) {
						notify(_('主路由与本机地址不在同一网段（掩码 ') + self.lanMask + _('），旁路由不能这样接'), 'error');
						return;
					}
				}
				if (!confirm(_('将把本机配为旁路由（本机 ') + (ip || _('自动挑空闲')) +
				    _('，上游 ') + up + _('），继续？'))) return;

				return self.apply(ip ? [ 'setup', 'bypass', up, ip ] : [ 'setup', 'bypass', up ],
					kind, true);
			};
		} else if (kind == 'dhcp') {
			var dIp = textInput(self.routerLanDefault, DEFAULT_LAN_ROUTER);

			body.push(field(_('本机地址'), dIp,
				_('本机 LAN 地址，默认 ') + DEFAULT_LAN_ROUTER + _('。')));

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
				'placeholder': _('宽带密码'), 'style': 'width:16em'
			});
			var pIp = textInput(self.routerLanDefault, DEFAULT_LAN_ROUTER);

			body.push(field(_('宽带账号'), userInput));
			body.push(field(_('宽带密码'), passInput));
			body.push(field(_('本机地址'), pIp,
				_('本机 LAN 地址，默认 ') + DEFAULT_LAN_ROUTER + _('。')));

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
			'class': 'cbi-button cbi-button-apply',
			'click': ui.createHandlerFn(self, function() { return self._apply(); })
		}, _('应用并继续'));

		var btnBack = E('button', {
			'class': 'cbi-button cbi-button-reset',
			'click': function() { self.paint('welcome'); }
		}, _('上一步'));

		return E('div', {}, [
			E('h2', {}, _('网络向导')),
			self.stepsBar(2),
			E('h3', {}, _(CARDS.filter(function(c) { return c.kind == kind; })[0].title)),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'cbi-section-node' }, body)
			]),
			E('div', { 'class': 'netmode-note' }, argsHint),
			E('div', { 'class': 'netmode-actions' }, [ btnApply, btnBack ])
		]);
	},

	apply: function(args, kind, ipChanged) {
		var self = this;
		notify(_('正在应用，网络会短暂中断…'));

		return run(args).then(function(out) {
			self.lastOut = out || _('已应用');

			/* 从参数/输出里取出最终本机 IP（地址是后端自动挑的时候只能看输出） */
			if (kind === 'bypass') {
				var m = /已挑空闲地址\s*([0-9.]+)/.exec(out || '') ||
				        /本机地址\s*:\s*([0-9.]+)/.exec(out || '');
				self.lanip = args[3] || (m ? m[1] : '') || self.lanip;
			}
			else if (kind === 'dhcp')
				self.lanip = args[2] || DEFAULT_LAN_ROUTER;
			else if (kind === 'pppoe')
				self.lanip = args[4] || DEFAULT_LAN_ROUTER;

			self.mode = (kind == 'bypass') ? 'bypass' : 'router';
			self.paint('done', kind);

			if (ipChanged) {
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
				_('（或只改需要走这台设备的终端）。防火墙已设 LAN masq，回程经本机。');
		} else {
			next = _('下一步：把光猫/上级设备的网线接在 WAN 口（') + self.wanDev +
				_('），终端连 LAN 口即可上网。');
		}

		var btnHome = E('a', {
			'class': 'cbi-button cbi-button-apply',
			'href': '/'
		}, _('进入后台'));

		var btnAgain = E('button', {
			'class': 'cbi-button cbi-button-reset',
			'click': function() { self.paint('welcome'); }
		}, _('再配置一次'));

		return E('div', {}, [
			E('h2', {}, _('网络向导')),
			self.stepsBar(3),
			E('div', { 'class': 'netmode-done' }, [
				E('div', { 'class': 'netmode-ok' }, '✓'),
				E('h3', {}, title),
				E('div', { 'class': 'cbi-map-descr' }, _('本机地址：') + self.lanip)
			]),
			E('div', { 'class': 'netmode-pre' }, self.lastOut),
			E('div', { 'class': 'netmode-note' }, next),
			E('div', { 'class': 'netmode-actions' }, [ btnHome, btnAgain ])
		]);
	}
});