/* 流光 · 性能调度 —— WebUI 交互层（无框架、纯本地） */
(function () {
  'use strict';
  var C = window.LGCore;
  var $ = function (id) { return document.getElementById(id); };

  var MODE_META = {
    powersave: {
      name: '省电', en: 'POWERSAVE', color: '#3ecfa5', desc: '压低上限，把电量留给更长的续航',
      icon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 19c0-8 5-13 14-13 0 9-5 13-13 13"/><path d="M5 19c2-4 5-7 9-9"/></svg>'
    },
    balance: {
      name: '均衡', en: 'BALANCE', color: '#56b6f5', desc: '在功耗与流畅之间取一个稳妥的平衡',
      icon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 4v16"/><path d="M5 7h14"/><path d="M5 7l-2.6 6a3 3 0 0 0 5.2 0z"/><path d="M19 7l-2.6 6a3 3 0 0 0 5.2 0z"/><path d="M8 20h8"/></svg>'
    },
    performance: {
      name: '性能', en: 'PERFORMANCE', color: '#8ce07a', desc: '日常默认档，足够从容顺滑',
      icon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M14 4c3.5 0 6 2.5 6 6-1.8 4-5.4 7.2-8.8 8.4l-3.6-3.6C8.8 11.4 12 7.8 14 4z"/><circle cx="14.6" cy="9.4" r="1.5"/><path d="M8 15.2l-2.6 2.6"/><path d="M6.4 11.8 4 14"/></svg>'
    },
    fast: {
      name: '极速', en: 'FAST', color: '#f3c64f', desc: '高负载与游戏场景的提速档',
      icon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M13 2.5 4.5 14H10l-1 7.5L18.5 10H13z"/></svg>'
    },
    crazy: {
      name: '狂暴', en: 'CRAZY', color: '#ff8298', desc: '不设 CPU 上限，释放硬件峰值（注意发热）',
      icon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3c1 4 6 6 6 11a6 6 0 0 1-12 0c0-2 1-3.4 2.2-5 .8 1.1 1.8 1.3 2 2.4C10.4 8.6 11 5.6 12 3z"/><path d="M12 21c-1.8 0-3-1.3-3-3 0-1.5 1-2.5 3-4.5 2 2 3 3 3 4.5 0 1.7-1.2 3-3 3z"/></svg>'
    }
  };
  var MODE_ORDER = ['powersave', 'balance', 'performance', 'fast', 'crazy'];
  var SCREEN_OFF_MODES = ['powersave', 'balance', 'performance'];

  var TOGGLE_NAMES = { burst: '启动爆发', battery_guard: '低电量守护', thermal_guard: '温控闸门', threads: '线程调度', display_oc: '屏幕超频', display_pin: '锁定最低刷新率', tempwall: '自定义温度墙', cfb_unlock: '厂商限频兼容', mi_unlock: '小米限频兼容' };

  // 性能系（性能 / 极速 / 狂暴）自定义温度墙四档阈值
  var TEMPWALLS = [
    { key: 'l1', label: 'L1 轻度收紧', desc: '达到该温度开始一级收紧（性能 / 极速 ×90%，狂暴 ×95%）。', min: 35, max: 95, def: 84 },
    { key: 'l2', label: 'L2 中度收紧', desc: '二级收紧（性能 / 极速 ×80%，狂暴 ×88%）。', min: 40, max: 100, def: 88 },
    { key: 'l3', label: 'L3 重度收紧', desc: '三级收紧（性能 / 极速 ×70%，狂暴 ×78%）。', min: 45, max: 105, def: 92 },
    { key: 'l4', label: 'L4 温度墙', desc: '最严档（性能 / 极速 ×55%，狂暴 ×60%），触碰后尽快降温。', min: 50, max: 110, def: 95 }
  ];

  var TUNERS = [
    { key: 'load_hi', label: '升极速阈值', desc: 'CPU 负载连续两拍 ≥ 该百分比时，自动调频升到「极速」。', min: 50, max: 95, step: 1, unit: '%' },
    { key: 'load_mid', label: '升性能阈值', desc: '亮屏非游戏时，负载 ≥ 该百分比即保持「性能」档。', min: 15, max: 70, step: 1, unit: '%' },
    { key: 'load_low', label: '轻载回落阈值', desc: '负载连续低于该百分比若干拍后，自动回落到「均衡」。', min: 5, max: 35, step: 1, unit: '%' },
    { key: 'idle_ticks', label: '轻载持续拍数', desc: '轻载需要连续多少拍（每拍约 3 秒）才回落均衡。', min: 2, max: 20, step: 1, unit: ' 拍' },
    { key: 'batt_low', label: '低电量守护阈值', desc: '未充电且电量 ≤ 该百分比时压到「省电」，显式分应用规则优先。', min: 5, max: 40, step: 1, unit: '%' },
    { key: 'burst_sec', label: '启动爆发时长', desc: '切入游戏 / 性能向规则应用后，短时高一档持续的秒数；0 为关闭。', min: 0, max: 30, step: 1, unit: ' 秒' }
  ];

  var PAGE_META = {
    overview: { eyebrow: 'OVERVIEW', title: '设备总览' },
    apps: { eyebrow: 'PER-APP RULES', title: '应用调度' },
    tuning: { eyebrow: 'TUNING', title: '调校与策略' },
    diag: { eyebrow: 'DIAGNOSTICS', title: '诊断与日志' },
    about: { eyebrow: 'ABOUT', title: '关于' }
  };

  // 纳西妲主题：按模式 / 状态变化的小提示
  var NAHIDA_LINES = {
    powersave: '把力量收一收，让草元素慢慢滋养——今天也轻松一点吧。',
    balance: '不疾不徐，刚刚好。就像须弥午后的微风。',
    performance: '交给我吧，日常的每一刻都会顺顺当当。',
    fast: '需要冲刺的时候，就让我来助你一臂之力！',
    crazy: '全部释放的话……记得留意温度，别太逞强哦。'
  };
  var NAHIDA_DEMO_LINE = '这是只读的梦境预览，连上模块后我才能看到真实的温度与频率哦。';
  var NAHIDA_PAUSED_LINE = '调度服务正在小憩，我已经把频率还给了系统的原始边界。';

  var S = {
    bridge: false, demo: false, page: 'overview', busy: false,
    status: {}, snap: { state: null, clusters: [] }, chart: [],
    rules: [], games: [], installed: [],
    caps: { rows: [], gen: {} }, tunables: {}, diag: [], logs: [], device: [],
    appTab: 'games', search: '',
    loaded: { history: false, apps: false, installed: false, tuning: false, diag: false, about: false },
    pollTimer: null, toastTimer: null
  };

  // ---------- 小工具 ----------
  function esc(s) {
    return String(s === undefined || s === null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }

  function toast(msg, kind) {
    var t = $('toast');
    t.textContent = String(msg);
    t.className = 'toast show' + (kind ? ' ' + kind : '');
    if (S.toastTimer) clearTimeout(S.toastTimer);
    S.toastTimer = setTimeout(function () { t.className = 'toast'; }, 2800);
  }

  function confirmDialog(title, message) {
    return new Promise(function (resolve) {
      var dlg = $('confirm-dialog');
      $('confirm-title').textContent = title;
      $('confirm-message').textContent = message;
      function onClose() { dlg.removeEventListener('close', onClose); resolve(dlg.returnValue === 'confirm'); }
      dlg.addEventListener('close', onClose);
      if (typeof dlg.showModal === 'function') dlg.showModal();
      else resolve(window.confirm(title + '\n' + message));
    });
  }

  function setConn(kind, text) {
    var el = $('conn');
    if (!kind) { el.hidden = true; return; }
    el.hidden = false;
    el.className = 'conn ' + kind;
    $('conn-text').textContent = text;
    $('conn-retry').hidden = kind === 'demo';
  }

  function run(action, args) {
    return C.exec(window, C.command(action, args || []));
  }

  function meta(mode) { return MODE_META[mode] || MODE_META.performance; }

  function gameName(pkg) {
    for (var i = 0; i < S.games.length; i++) if (S.games[i].pkg === pkg && S.games[i].name) return S.games[i].name;
    for (var j = 0; j < S.rules.length; j++) if (S.rules[j].pkg === pkg && S.rules[j].label) return S.rules[j].label;
    return '';
  }

  function fgName(pkg) {
    if (!pkg || pkg === 'none' || pkg === '-') return '—';
    var n = gameName(pkg);
    return n || pkg;
  }

  // ---------- 启动 / 桥接 ----------
  function bridgeAvailable() {
    return !!(window.ksu && typeof window.ksu.exec === 'function');
  }

  async function loadStatus() {
    var r = await run('status');
    S.status = C.parseKv(r.stdout);
    $('about-version').textContent = S.status.version || 'v-';
  }

  async function loadSnapshot() {
    var r = await run('snapshot');
    S.snap = C.parseSnapshot(r.stdout);
    return S.snap;
  }

  async function loadHistory() {
    try {
      var r = await run('history', [180]);
      var arr = C.parseHistory(r.stdout);
      if (arr.length) {
        S.chart = arr.map(function (h) { return { ts: h.ts, load: h.load, temp: h.temp }; });
      }
      S.loaded.history = true;
      drawChart();
    } catch (_) { /* 历史读取失败不影响页面 */ }
  }

  async function loadAppsData(force) {
    var results = await Promise.all([run('rules'), run('games')]);
    S.rules = C.parseRules(results[0].stdout);
    S.games = C.parseGames(results[1].stdout);
    if (!S.loaded.installed || force) {
      try {
        var r = await run('installed');
        S.installed = C.parseInstalled(r.stdout);
        S.loaded.installed = true;
      } catch (_) { /* pm 不可用时保留旧列表 */ }
    }
    S.loaded.apps = true;
  }

  async function loadTuningData() {
    var results = await Promise.all([run('tunables'), run('caps'), run('status')]);
    S.tunables = C.parseTunables(results[0].stdout);
    S.caps = C.parseCaps(results[1].stdout);
    S.status = C.parseKv(results[2].stdout);
    S.loaded.tuning = true;
  }

  async function loadDiagData() {
    var results = await Promise.all([run('diag'), run('logs', [80]), run('status')]);
    S.diag = C.parseDiag(results[0].stdout);
    S.logs = C.parseLogs(results[1].stdout);
    S.status = C.parseKv(results[2].stdout);
    $('about-version').textContent = S.status.version || 'v-';
    S.loaded.diag = true;
  }

  async function loadAboutData(force) {
    if (S.loaded.about && !force) return;
    try {
      var r = await run('device');
      S.device = C.parseDevice(r.stdout);
      S.loaded.about = true;
    } catch (_) { /* ignore */ }
  }

  async function ensurePageData(page, force) {
    if (S.demo) return;
    if (page === 'overview') {
      if (force || !S.loaded.history) await loadHistory();
    } else if (page === 'apps') {
      await loadAppsData(!!force);
    } else if (page === 'tuning') {
      await loadTuningData();
    } else if (page === 'diag') {
      await loadDiagData();
    } else if (page === 'about') {
      await loadAboutData(!!force);
    }
  }

  async function reloadAll(force) {
    if (S.demo) return;
    try { await loadStatus(); } catch (err) { setConn('err', '读取状态失败：' + err.message); }
    try { await loadSnapshot(); } catch (_) { /* 保留旧快照 */ }
    updateOverview();
    try { await ensurePageData(S.page, !!force); } catch (err) { toast(err.message || String(err), 'err'); }
    renderPage(S.page);
  }

  async function act(fn, okMsg) {
    if (S.demo) { toast('只读预览：未检测到 KernelSU 桥接，无法执行操作', 'err'); return false; }
    if (S.busy) return false;
    S.busy = true;
    document.body.classList.add('is-busy');
    try {
      var r = await fn();
      await reloadAll(true);
      if (okMsg) toast(typeof okMsg === 'function' ? okMsg(r) : okMsg, 'ok');
      return true;
    } catch (err) {
      toast(err && err.message ? err.message : String(err), 'err');
      await reloadAll(true);
      return false;
    } finally {
      S.busy = false;
      document.body.classList.remove('is-busy');
    }
  }

  // ---------- 图表 ----------
  function pushChart(point) {
    var last = S.chart[S.chart.length - 1];
    if (last && point.ts <= last.ts) point.ts = last.ts + 1;
    S.chart.push(point);
    if (S.chart.length > 300) S.chart = S.chart.slice(-200);
  }

  function drawChart() {
    var cv = $('spark');
    if (!cv) return;
    var cssW = cv.clientWidth || 320;
    var cssH = 132;
    var dpr = Math.min(2, window.devicePixelRatio || 1);
    if (cv.width !== Math.round(cssW * dpr) || cv.height !== Math.round(cssH * dpr)) {
      cv.width = Math.round(cssW * dpr);
      cv.height = Math.round(cssH * dpr);
    }
    var ctx = cv.getContext('2d');
    if (!ctx) return;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, cssW, cssH);
    var data = S.chart.slice(-90);
    var empty = data.length < 2;
    $('chart-empty').hidden = !empty;
    cv.style.visibility = empty ? 'hidden' : 'visible';
    if (empty) return;

    var style = getComputedStyle(document.documentElement);
    var lineCol = (style.getPropertyValue('--line') || 'rgba(255,255,255,.1)').trim();
    var muted = (style.getPropertyValue('--muted') || '#888').trim();
    var loadCol = (style.getPropertyValue('--chart-load') || '#8ce07a').trim();
    var tempCol = (style.getPropertyValue('--chart-temp') || '#f3c64f').trim();
    var padL = 30, padR = 10, padT = 10, padB = 20;
    var W = cssW - padL - padR, H = cssH - padT - padB;
    ctx.font = '10px ui-monospace, Menlo, Consolas, monospace';
    ctx.lineWidth = 1;
    [0, 25, 50, 75, 100].forEach(function (v) {
      var y = padT + H * (1 - v / 100);
      ctx.strokeStyle = lineCol;
      ctx.beginPath(); ctx.moveTo(padL, y + 0.5); ctx.lineTo(cssW - padR, y + 0.5); ctx.stroke();
      ctx.fillStyle = muted; ctx.textAlign = 'right';
      ctx.fillText(String(v), padL - 5, y + 3);
    });
    var ts0 = data[0].ts, ts1 = data[data.length - 1].ts;
    var span = Math.max(1, ts1 - ts0);
    function xOf(ts) { return padL + W * ((ts - ts0) / span); }
    function yOf(v, minV, maxV) {
      var t = Math.max(0, Math.min(1, (v - minV) / (maxV - minV)));
      return padT + H * (1 - t);
    }
    function lineFor(key, minV, maxV, color) {
      ctx.beginPath(); ctx.lineWidth = 2; ctx.lineJoin = 'round'; ctx.lineCap = 'round'; ctx.strokeStyle = color;
      data.forEach(function (p, i) {
        var x = xOf(p.ts), y = yOf(p[key], minV, maxV);
        if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
      });
      ctx.stroke();
      var last = data[data.length - 1];
      ctx.beginPath(); ctx.arc(xOf(last.ts), yOf(last[key], minV, maxV), 3, 0, Math.PI * 2);
      ctx.fillStyle = color; ctx.fill();
    }
    lineFor('load', 0, 100, loadCol);
    lineFor('temp', 20, 100, tempCol);
    ctx.fillStyle = muted; ctx.textAlign = 'left';
    ctx.fillText('-' + Math.max(1, Math.round(span / 60)) + ' 分钟', padL, cssH - 4);
    ctx.textAlign = 'right';
    ctx.fillText('现在', cssW - padR, cssH - 4);
  }

  // ---------- 渲染：总览 ----------
  function buildStatic() {
    $('mode-grid').innerHTML = MODE_ORDER.map(function (m) {
      var metaObj = meta(m);
      return '<button type="button" class="mode-btn" data-mode="' + m + '" style="--mc:' + metaObj.color + '" aria-pressed="false" title="' + esc(metaObj.desc) + '">' +
        metaObj.icon + '<b>' + metaObj.name + '</b><small>' + metaObj.en + '</small></button>';
    }).join('');

    $('tuner-list').innerHTML = TUNERS.map(function (t) {
      return '<div class="tuner"><div class="tuner-head"><b>' + esc(t.label) + '</b><output id="tv-' + t.key + '">—</output></div>' +
        '<p>' + esc(t.desc) + '</p>' +
        '<input type="range" id="tr-' + t.key + '" data-tune="' + t.key + '" min="' + t.min + '" max="' + t.max + '" step="' + t.step + '" value="' + t.min + '" aria-label="' + esc(t.label) + '"></div>';
    }).join('');

    $('tempwall-list').innerHTML = TEMPWALLS.map(function (t) {
      return '<div class="tuner"><div class="tuner-head"><b>' + esc(t.label) + '</b><output id="twv-' + t.key + '">—</output></div>' +
        '<p>' + esc(t.desc) + '</p>' +
        '<input type="range" id="tw-' + t.key + '" data-tempwall="' + t.key + '" min="' + t.min + '" max="' + t.max + '" step="1" value="' + t.def + '" aria-label="' + esc(t.label) + '"></div>';
    }).join('');

    $('screen-off').innerHTML = SCREEN_OFF_MODES.map(function (m) {
      return '<option value="' + m + '">' + meta(m).name + ' · ' + meta(m).desc + '</option>';
    }).join('');
  }

  function updateOverview() {
    var st = S.status || {};
    var live = S.snap.state || {};
    var mode = C.validMode(st.mode) ? st.mode : (live.mode || 'performance');
    var m = meta(mode);
    $('hero-mode').textContent = m.name;
    $('hero-mode').setAttribute('data-mode', mode);
    $('hero-desc').textContent = m.desc;

    var enabled = st.enabled !== 'off';
    var daemon = live.daemon || st.daemon || 'stopped';
    var chip = $('chip-daemon');
    if (S.demo) { chip.textContent = '只读预览'; chip.className = 'chip warn'; }
    else if (!enabled) { chip.textContent = '已暂停'; chip.className = 'chip warn'; }
    else if (daemon === 'running') { chip.textContent = '调度运行中'; chip.className = 'chip ok'; }
    else { chip.textContent = '引擎未运行'; chip.className = 'chip bad'; }
    $('chip-mode-type').textContent = st.auto === 'on' ? '自动调频' : '手动锁定';
    $('chip-fg').textContent = '前台 ' + fgName(live.fg || (S.snap.state && S.snap.state.fg));
    $('chip-screen').textContent = live.screen === 'asleep' ? '熄屏' : '亮屏';

    var tip = NAHIDA_LINES[mode] || NAHIDA_LINES.performance;
    if (S.demo) tip = NAHIDA_DEMO_LINE;
    else if (!enabled) tip = NAHIDA_PAUSED_LINE;
    $('nahida-line').textContent = tip;

    var buttons = document.querySelectorAll('.mode-btn');
    for (var i = 0; i < buttons.length; i++) {
      var b = buttons[i];
      var active = b.getAttribute('data-mode') === mode;
      b.classList.toggle('active', active);
      b.setAttribute('aria-pressed', active ? 'true' : 'false');
      b.disabled = !S.demo && !enabled;
    }

    var map = {
      engine: enabled ? 'on' : 'off',
      auto: st.auto === 'on' ? 'on' : 'off',
      burst: st.burst === 'on' ? 'on' : 'off',
      battery_guard: st.battery_guard === 'on' ? 'on' : 'off',
      thermal_guard: st.thermal_guard === 'on' ? 'on' : 'off',
      threads: st.threads === 'on' ? 'on' : 'off',
      display_oc: st.display_oc === 'on' ? 'on' : 'off',
      display_pin: st.display_pin === 'on' ? 'on' : 'off',
      tempwall: st.tempwall === 'on' ? 'on' : 'off',
      cfb_unlock: st.cfb_unlock !== 'off' ? 'on' : 'off',
      mi_unlock: st.mi_unlock !== 'off' ? 'on' : 'off'
    };
    var toggles = document.querySelectorAll('[data-toggle]');
    for (var j = 0; j < toggles.length; j++) {
      var tb = toggles[j];
      var on = map[tb.getAttribute('data-toggle')] === 'on';
      tb.setAttribute('aria-checked', on ? 'true' : 'false');
      tb.disabled = false;
    }

    var load = live.load || 0;
    $('gauge-val').textContent = String(load);
    var arc = $('gauge-arc');
    var circ = 2 * Math.PI * 50;
    arc.style.strokeDasharray = circ.toFixed(1);
    arc.style.strokeDashoffset = (circ * (1 - load / 100)).toFixed(1);

    $('m-temp').textContent = (live.temp || 0) + '°C';
    $('m-temp-sub').textContent = live.btemp > 0 ? ('电池 ' + live.btemp + '°C') : 'CPU / SoC 热区';
    $('m-batt').textContent = (live.batt || 0) + '%';
    $('m-batt-sub').textContent = live.charging ? '充电中' : '未充电';
    var lvl = live.level || 0;
    $('m-level').textContent = lvl > 0 ? ('L' + lvl) : '正常';
    $('m-level-sub').textContent = lvl > 0 ? ('上限系数 ' + C.thermalPct(mode, lvl) + '%') : '未触发温控';
    $('m-fg').textContent = fgName(live.fg);
    $('m-fg').title = live.fg || '';
    $('m-fg-sub').textContent = live.fg && live.fg !== 'none' ? live.fg : '未识别到前台应用';

    renderClusters();
    drawChart();
  }

  function renderClusters() {
    var list = S.snap.clusters || [];
    $('cluster-count').textContent = list.length + ' 簇';
    if (!list.length) {
      $('clusters').innerHTML = '<p class="empty">未读取到 cpufreq 策略节点。</p>';
      return;
    }
    $('clusters').innerHTML = list.map(function (c, i) {
      var curPct = c.hwmax > 0 ? Math.min(100, c.cur / c.hwmax * 100) : 0;
      var capPct = c.hwmax > 0 ? Math.min(100, c.max / c.hwmax * 100) : 0;
      return '<div class="cluster">' +
        '<div class="cluster-head"><span class="cluster-name">簇 ' + i + ' · ' + c.nr + ' 核 <em>' + esc(c.id) + '</em></span>' +
        '<span class="cluster-val">' + esc(C.khzText(c.cur)) + ' <i>/ 上限 ' + esc(C.khzText(c.max)) + '</i></span></div>' +
        '<div class="bar"><div class="bar-fill" style="width:' + curPct.toFixed(1) + '%"></div>' +
        '<div class="bar-cap" style="left:' + capPct.toFixed(1) + '%" title="当前模式上限"></div></div></div>';
    }).join('');
  }

  // ---------- 渲染：应用 ----------
  function modeSelectHtml(pkg, currentMode, isGameDefault) {
    var opts = '<option value="__none__">' + (isGameDefault ? '默认 · 极速' : '默认 · 跟随') + '</option>';
    MODE_ORDER.forEach(function (m) {
      opts += '<option value="' + m + '"' + (m === currentMode ? ' selected' : '') + '>' + meta(m).name + '</option>';
    });
    return '<div class="select-wrap"><select data-rule-pkg="' + esc(pkg) + '" aria-label="为 ' + esc(pkg) + ' 设置调度模式">' + opts + '</select></div>';
  }

  function ruleModeOf(pkg) {
    for (var i = 0; i < S.rules.length; i++) if (S.rules[i].pkg === pkg) return S.rules[i].mode;
    return '';
  }

  function renderApps() {
    var st = S.status || {};
    $('screen-off').value = C.validMode(st.screen_off_mode) ? st.screen_off_mode : 'powersave';

    // 已绑定规则
    var rulesHtml = S.rules.map(function (r) {
      return '<div class="row"><div class="row-main"><span class="row-title">' + esc(r.label) + '</span><span class="row-sub">' + esc(r.pkg) + '</span></div>' +
        modeSelectHtml(r.pkg, r.mode, false) + '</div>';
    }).join('');
    $('rules-list').innerHTML = rulesHtml;
    $('rules-empty').hidden = S.rules.length > 0;
    $('rules-count').textContent = S.rules.length + ' 条';

    // 子标签
    var tabs = document.querySelectorAll('[data-apptab]');
    for (var i = 0; i < tabs.length; i++) {
      tabs[i].setAttribute('aria-selected', tabs[i].getAttribute('data-apptab') === S.appTab ? 'true' : 'false');
    }
    $('panel-games').hidden = S.appTab !== 'games';
    $('panel-installed').hidden = S.appTab !== 'installed';

    var q = S.search.trim().toLowerCase();
    function hit(text) { return !q || String(text).toLowerCase().indexOf(q) !== -1; }

    var games = S.games.filter(function (g) { return hit(g.name) || hit(g.pkg); });
    $('games-list').innerHTML = games.map(function (g) {
      var title = g.name && g.name !== g.pkg ? g.name : g.pkg;
      var sub = g.name && g.name !== g.pkg ? g.pkg : '内置游戏';
      return '<div class="row"><div class="row-main"><span class="row-title">' + esc(title) +
        (g.custom ? '<span class="badge custom">手动添加</span>' : '') + '</span><span class="row-sub">' + esc(sub) + '</span></div>' +
        (g.custom ? '<button class="btn ghost del" type="button" data-del-game="' + esc(g.pkg) + '">移出</button>' : '') +
        modeSelectHtml(g.pkg, ruleModeOf(g.pkg), true) + '</div>';
    }).join('');
    if (!games.length) $('games-list').innerHTML = '<p class="empty">没有匹配的游戏。</p>';
    $('games-count').textContent = '内置 ' + S.games.filter(function (g) { return !g.custom; }).length + ' 款 · 手动添加 ' +
      S.games.filter(function (g) { return g.custom; }).length + ' 款' + (q ? ' · 筛选后 ' + games.length + ' 款' : '');

    var inst = S.installed.filter(function (a) { return hit(a.pkg) || hit(a.label); });
    var shown = inst.slice(0, 150);
    $('installed-list').innerHTML = shown.map(function (a) {
      var title = a.label || a.pkg;
      return '<div class="row"><div class="row-main"><span class="row-title">' + esc(title) + '</span>' +
        (a.label ? '<span class="row-sub">' + esc(a.pkg) + '</span>' : '') + '</div>' +
        modeSelectHtml(a.pkg, ruleModeOf(a.pkg), false) + '</div>';
    }).join('');
    if (!inst.length) $('installed-list').innerHTML = '<p class="empty">没有匹配的已安装应用。</p>';
    $('installed-count').textContent = '已安装第三方应用 ' + S.installed.length + ' 个' + (q ? ' · 筛选后 ' + inst.length + ' 个' : '') +
      (inst.length > shown.length ? ' · 仅显示前 150 个，请用搜索缩小范围' : '');
  }

  // ---------- 渲染：调校 ----------
  function tuneDisplay(key, val) {
    var t = null;
    for (var i = 0; i < TUNERS.length; i++) if (TUNERS[i].key === key) t = TUNERS[i];
    return val + (t ? t.unit : '');
  }

  function renderTuning() {
    TUNERS.forEach(function (t) {
      var inp = $('tr-' + t.key);
      var out = $('tv-' + t.key);
      if (!inp) return;
      var v = S.tunables[t.key];
      if (v === undefined) v = t.min;
      inp.value = String(v);
      out.textContent = tuneDisplay(t.key, v);
      var fill = ((v - t.min) / (t.max - t.min)) * 100;
      inp.style.setProperty('--fill', Math.max(0, Math.min(100, fill)).toFixed(1) + '%');
      inp.disabled = S.demo;
    });

    // 温度墙
    var twOn = S.status.tempwall === 'on';
    $('tempwall-pill').textContent = twOn ? '自定义生效中' : '内置默认';
    $('tempwall-pill').className = 'pill' + (twOn ? ' leaf-pill' : '');
    TEMPWALLS.forEach(function (t) {
      var inp = $('tw-' + t.key);
      var out = $('twv-' + t.key);
      if (!inp) return;
      var raw = S.status['tempwall_' + t.key];
      var v = Number(raw);
      if (raw === undefined || raw === '' || !isFinite(v)) v = t.def;
      inp.value = String(v);
      out.textContent = v + '℃';
      var fill = ((v - t.min) / (t.max - t.min)) * 100;
      inp.style.setProperty('--fill', Math.max(0, Math.min(100, fill)).toFixed(1) + '%');
      inp.disabled = S.demo;
    });

    var soc = S.status.soc || '__generic__';
    $('caps-soc').textContent = soc === '__generic__' ? '通用百分比' : soc;

    // ---- 线程调度 / 屏幕超频 ----
    var st2 = S.status || {};
    var tOn = st2.threads === 'on';
    var tPrime = st2.threads_strategy === 'prime';
    var tSup = st2.threads_supported !== '0';
    $('threads-pill').textContent = tOn ? (tSup ? '已开启' : '已开启 · 缺少 taskset') : '未开启';
    $('threads-pill').className = 'pill' + (tOn && tSup ? ' leaf-pill' : '');
    var tbtns = document.querySelectorAll('#thread-strategy [data-tstrategy]');
    for (var ti = 0; ti < tbtns.length; ti++) {
      var tval = tbtns[ti].getAttribute('data-tstrategy');
      tbtns[ti].setAttribute('aria-selected', tval === (tPrime ? 'prime' : 'smart') ? 'true' : 'false');
    }
    var tline;
    if (!tSup) tline = '未检测到 taskset 命令，线程调度在当前设备不可用。';
    else if (!tOn) tline = '当前未开启；开启后，前台游戏或性能向规则应用的关键线程会绑定到高频簇。';
    else if (st2.threads_pkg && st2.threads_pkg !== '-' && Number(st2.threads_bound) > 0) {
      tline = '当前绑定：' + fgName(st2.threads_pkg) + ' · ' + st2.threads_bound + ' 个关键线程（' + (tPrime ? '激进' : '智能') + '策略）';
    } else {
      tline = '已开启，等待前台游戏或性能向规则应用进入（' + (tPrime ? '激进' : '智能') + '策略）。';
    }
    $('threads-status').textContent = tline;

    var dOn = st2.display_oc === 'on';
    var dModes = String(st2.display_modes || '').split(' ').filter(function (x) { return /^\d+$/.test(x); });
    var dStock = Number(st2.display_stock_max || 0);
    var dHz = String(st2.display_hz || 'auto');
    var dSel = $('display-hz');
    var dOpts = '<option value="auto">自动 · 最高' + (dStock > 0 ? ' ' + dStock + ' Hz' : '（未知）') + '</option>';
    var dSeen = {};
    dModes.forEach(function (m) { if (!dSeen[m]) { dSeen[m] = 1; dOpts += '<option value="' + m + '">' + m + ' Hz</option>'; } });
    if (dHz !== 'auto' && !dSeen[dHz]) dOpts += '<option value="' + esc(dHz) + '">自定义 ' + esc(dHz) + ' Hz</option>';
    dSel.innerHTML = dOpts;
    dSel.value = dHz === 'auto' ? 'auto' : dHz;
    if (dHz !== 'auto' && !dSeen[dHz]) $('display-hz-custom').value = dHz; else $('display-hz-custom').value = '';
    $('display-sf').value = st2.display_sf && st2.display_sf !== 'off' ? st2.display_sf : '';
    $('display-modes-sub').textContent = dModes.length
      ? ('面板档位 ' + dModes.join(' / ') + ' Hz' + (dStock > 0 ? '（最高 ' + dStock + ' Hz）' : ''))
      : '未检测到面板档位，可手动填写 Hz';
    var dOcNow = st2.display_oc_now === '1';
    var dTarget = Number(st2.display_target || 0);
    if (!dOn) {
      $('display-pill').textContent = '未开启';
      $('display-pill').className = 'pill';
    } else if (dOcNow && dStock > 0) {
      $('display-pill').textContent = '超频 +' + (dTarget - dStock) + ' Hz';
      $('display-pill').className = 'pill leaf-pill';
    } else {
      $('display-pill').textContent = '已开启';
      $('display-pill').className = 'pill leaf-pill';
    }
    var dParts = [];
    if (dStock > 0) dParts.push('面板声明最高 ' + dStock + ' Hz');
    if (st2.display_peak && st2.display_peak !== '0') dParts.push('当前 peak ' + st2.display_peak + ' Hz');
    if (st2.display_min && st2.display_min !== '0') dParts.push('min ' + st2.display_min + ' Hz');
    if (dOn) dParts.push('目标 ' + (dTarget || dHz) + ' Hz');
    if (st2.display_sf && st2.display_sf !== 'off') {
      dParts.push('SF 索引 ' + st2.display_sf + (st2.display_sf_state === 'ok' ? ' 已调用' : st2.display_sf_state === 'fail' ? ' 调用失败' : ''));
    }
    if (dOn && dOcNow) dParts.push('超频是否生效取决于内核 / 面板');
    $('display-status').textContent = (dParts.length ? dParts.join(' · ') : '尚未检测面板刷新率') + '。';

    // 厂商限频兼容（OPLUS cpufreq_bouncing / CFB）
    var cfbPres = st2.cfb_present === '1';
    $('cfb-card').hidden = !cfbPres;
    if (cfbPres) {
      var cfbUnlock = st2.cfb_unlock !== 'off';
      var cfbVal = String(st2.cfb_state === undefined ? '' : st2.cfb_state);
      $('cfb-pill').textContent = cfbUnlock ? (cfbVal === '0' ? '兼容生效中' : '等待接管') : '兼容已关闭';
      $('cfb-pill').className = 'pill' + (cfbUnlock && cfbVal === '0' ? ' leaf-pill' : '');
      $('cfb-status').textContent = cfbVal === ''
        ? '未读取到 cpufreq_bouncing 状态。'
        : ('cpufreq_bouncing 当前 enable=' + cfbVal + (cfbUnlock
          ? '；调度期间由本模块每拍看护重新关闭，暂停调度 / 卸载 / 关闭兼容开关时恢复原值。'
          : '；兼容开关已关闭，scaling_max_freq 可能被厂商限频覆盖。'));
    }
    // 小米限频兼容（migt / mi_game 狂暴引擎 + FEAS perfmgr + mi_thermald cpu_limits）
    var miPres = st2.mi_present === '1' || st2.mi_thermal_present === '1';
    $('mi-card').hidden = !miPres;
    if (miPres) {
      var miUnlock = st2.mi_unlock !== 'off';
      var miAct = st2.mi_active === '1';
      var miThermal = String(st2.mi_thermal_state || '');
      var miComp = [];
      if (st2.mi_migt === '1') miComp.push('migt 狂暴引擎');
      if (st2.mi_perfmgr === '1') miComp.push('FEAS perfmgr');
      if (st2.mi_thermal_present === '1') miComp.push('mi_thermald CPU 温控');
      var miPf = String(st2.mi_pf_state === undefined ? '' : st2.mi_pf_state);
      var miAnyAct = miAct || miThermal === 'active';
      $('mi-pill').textContent = !miUnlock ? '兼容已关闭' : (miThermal === 'hot' ? '温控已归还' : (miAnyAct ? '兼容生效中' : '待命'));
      $('mi-pill').className = 'pill' + (miUnlock && miAnyAct ? ' leaf-pill' : '');
      var miMsg = '';
      if (miUnlock) {
        if (miThermal === 'active') miMsg = 'mi_thermald CPU 限频已接管（拦截 cpu_limits 与各簇 scaling_max_freq，保留 GPU / 充电 / 屏幕温控；≥80℃ 自动归还）';
        else if (miThermal === 'hot') miMsg = 'CPU 温度较高，已归还 mi_thermald CPU 温控，≤70℃ 后自动重新接管';
        else if (st2.mi_thermal_present === '1') miMsg = 'mi_thermald CPU 温控将在引擎首拍自动接管（≥80℃ 自动归还）';
        if (miAct) miMsg += (miMsg ? '；' : '') + 'migt / perfmgr / msm_performance 已按原值接管，调度期间由本模块每拍看护，暂停 / 卸载 / 关闭开关时恢复';
        $('mi-status').textContent = '检测到 ' + (miComp.length ? miComp.join(' + ') : '小米限频组件')
          + (miPf !== '' ? '（perfmgr_enable=' + miPf + '）' : '')
          + (miMsg ? '；' + miMsg + '。' : '');
      } else {
        $('mi-status').textContent = '检测到 ' + (miComp.length ? miComp.join(' + ') : '小米限频组件')
          + (miPf !== '' ? '（perfmgr_enable=' + miPf + '）' : '')
          + '；兼容开关已关闭，scaling_max_freq 可能被厂商限频覆盖。';
      }
    }
    var table = $('caps-table');
    var caps = S.caps || { rows: [], gen: {} };
    if (caps.rows && caps.rows.length) {
      var clusters = [];
      caps.rows.forEach(function (r) { if (clusters.indexOf(r.cluster) === -1) clusters.push(r.cluster); });
      clusters.sort(function (a, b) { return a - b; });
      var html = '<thead><tr><th>模式</th>' + clusters.map(function (c) { return '<th>簇 ' + c + '</th>'; }).join('') + '</tr></thead><tbody>';
      MODE_ORDER.forEach(function (mode) {
        html += '<tr><td><span class="m-dot" style="background:' + meta(mode).color + '"></span>' + meta(mode).name + '</td>';
        clusters.forEach(function (c) {
          var row = null;
          for (var i = 0; i < caps.rows.length; i++) {
            if (caps.rows[i].mode === mode && caps.rows[i].cluster === c) { row = caps.rows[i]; break; }
          }
          if (!row) { html += '<td>—</td>'; return; }
          if (row.mhz <= 0) {
            html += '<td class="cap-max">MAX<span class="cap-sub">峰值 ' + esc(C.mhzText(row.typical)) + '</span></td>';
          } else {
            html += '<td>' + esc(C.mhzText(row.mhz)) + '<span class="cap-sub">峰值 ' + esc(C.mhzText(row.typical)) + '</span></td>';
          }
        });
        html += '</tr>';
      });
      html += '</tbody>';
      table.innerHTML = html;
      var capsNote = '由 SoC 功耗模型在构建期折算成每簇上限；运行期选择不超过目标值的最高真实 OPP，温控开启时再乘档位百分比（性能/极速 90→80→70→55%，狂暴 95→88→78→60%，均衡/省电 85→70→55→40%）。';
      if (st2.soc_strategy === 'adaptive') capsNote += ' 当前运行期为自适应模式：运行期簇布局与该平台配置不同，实际按策略表各档平均比例 × 各 cpufreq policy 的真实最高频点折算。';
      $('caps-note').textContent = capsNote;
    } else {
      table.innerHTML = '';
      var genText = MODE_ORDER.map(function (m) { return meta(m).name + ' ' + (caps.gen[m] || 0) + '%'; }).join(' · ');
      $('caps-note').textContent = '未匹配到本机 SoC 功耗模型，使用通用百分比上限：' + genText + '（再乘温控系数）。';
    }
  }

  // ---------- 渲染：诊断 ----------
  function renderDiag() {
    var stSoc = S.status || {};
    var socId = stSoc.soc || '__generic__';
    var strat = stSoc.soc_strategy || 'generic';
    var srcMap = { topology: '拓扑指纹', alias: '属性别名', generic: '通用兜底' };
    var stratMap = { table: '策略表', adaptive: '自适应折算', generic: '通用百分比' };
    var topo = String(stSoc.soc_topology || '');
    var topoParts = [];
    var tp = topo.split(':');
    for (var ti = 0; ti + 1 < tp.length; ti += 2) {
      if (/^\d+$/.test(tp[ti]) && /^\d+$/.test(tp[ti + 1])) {
        topoParts.push(tp[ti] + '×' + (Number(tp[ti + 1]) / 1000).toFixed(2).replace(/\.?0+$/, '') + 'GHz');
      }
    }
    $('soc-name').textContent = socId === '__generic__' ? '未匹配平台模型' : socId;
    $('soc-pill').textContent = stratMap[strat] || '通用百分比';
    $('soc-pill').className = 'pill' + (strat === 'generic' ? '' : ' leaf-pill');
    var socDetail = '识别来源：' + (srcMap[stSoc.soc_source] || stSoc.soc_source || '—') +
      ' · 策略表 ' + (stSoc.profile_rows || '0') + ' 行 · 运行期识别 ' + (stSoc.policy_count || '0') + ' 个 cpufreq policy';
    if (topoParts.length) socDetail += '（' + topoParts.join(' + ') + '）';
    socDetail += '。';
    if (strat === 'table') socDetail += '簇布局与平台配置一致，按策略表逐簇选择真实 OPP 上限。';
    else if (strat === 'adaptive') socDetail += '簇布局与配置不同（如 for Galaxy 合并簇 / 屏蔽核 / 频点变体），按模型各档平均比例 × 各 policy 真实最高频点自适应折算。';
    else socDetail += '未匹配到功耗模型，使用通用百分比上限（55/75/90/95/100%）。';
    $('soc-detail').textContent = socDetail;
    var icons = { ok: '✓', warn: '!', fail: '✕' };
    if (!S.diag.length) {
      $('diag-list').innerHTML = '<p class="empty">暂无体检结果，点击「重新检测」。</p>';
    } else {
      $('diag-list').innerHTML = S.diag.map(function (d) {
        return '<div class="diag-item"><span class="diag-ic ' + d.level + '">' + (icons[d.level] || '?') + '</span>' +
          '<div class="diag-body"><b>' + esc(d.item) + '</b><span>' + esc(d.detail) + '</span></div></div>';
      }).join('');
    }
    var logs = S.logs.slice().reverse();
    $('log-count').textContent = S.logs.length + ' 条';
    if (!logs.length) {
      $('log-list').innerHTML = '<p class="empty">暂无日志。</p>';
    } else {
      $('log-list').innerHTML = logs.map(function (l) {
        var time = l.time.length >= 19 ? l.time.slice(5, 19) : l.time;
        return '<div class="log-item"><span class="log-time">' + esc(time) + '</span>' +
          '<span class="log-lv ' + l.level + '">' + l.level + '</span>' +
          '<span class="log-tag">' + esc(l.tag) + '</span><span class="log-msg">' + esc(l.msg) + '</span></div>';
      }).join('');
    }
  }

  // ---------- 渲染：关于 ----------
  function renderAbout() {
    $('about-version').textContent = (S.status && S.status.version) || 'v-';
    if (S.device && S.device.length) {
      $('device-info').innerHTML = S.device.map(function (d) {
        return '<div class="kv-row"><dt>' + esc(d.label) + '</dt><dd>' + esc(d.value) + '</dd></div>';
      }).join('');
    } else {
      $('device-info').innerHTML = '<div class="kv-row"><dt>设备信息</dt><dd>读取中或不可用</dd></div>';
    }
  }

  // ---------- 页面切换 ----------
  function renderPage(page) {
    if (page === 'overview') updateOverview();
    else if (page === 'apps') renderApps();
    else if (page === 'tuning') renderTuning();
    else if (page === 'diag') renderDiag();
    else if (page === 'about') renderAbout();
  }

  function setPage(page) {
    if (!PAGE_META[page]) page = 'overview';
    S.page = page;
    var secs = document.querySelectorAll('section.page');
    for (var i = 0; i < secs.length; i++) secs[i].hidden = secs[i].getAttribute('data-page') !== page;
    var links = document.querySelectorAll('nav a[data-nav]');
    for (var j = 0; j < links.length; j++) {
      if (links[j].getAttribute('data-nav') === page) links[j].setAttribute('aria-current', 'page');
      else links[j].removeAttribute('aria-current');
    }
    $('page-title').textContent = PAGE_META[page].title;
    $('page-eyebrow').textContent = PAGE_META[page].eyebrow;
    renderPage(page);
    window.scrollTo(0, 0);
    if (S.bridge) {
      ensurePageData(page, false).then(function () { renderPage(page); }).catch(function () { /* 保持旧内容 */ });
    }
  }

  // ---------- 事件 ----------
  function bindEvents() {
    $('theme-toggle').addEventListener('click', function () {
      var html = document.documentElement;
      var next = html.getAttribute('data-theme') === 'light' ? 'dark' : 'light';
      html.setAttribute('data-theme', next);
      try { localStorage.setItem('lg-theme', next); } catch (_) { /* ignore */ }
      drawChart();
    });

    window.addEventListener('hashchange', function () {
      var p = location.hash.replace('#', '');
      if (PAGE_META[p]) setPage(p);
    });

    $('refresh').addEventListener('click', function () {
      if (S.demo) { toast('只读预览', 'info'); return; }
      reloadAll(false).then(function () { toast('已刷新', 'ok'); });
    });

    $('conn-retry').addEventListener('click', function () { location.reload(); });

    $('mode-grid').addEventListener('click', function (ev) {
      var btn = ev.target.closest ? ev.target.closest('.mode-btn') : null;
      if (!btn) return;
      var m = btn.getAttribute('data-mode');
      if (!C.validMode(m)) return;
      if (S.status.enabled === 'off') { toast('调度服务已暂停，请先开启「调度服务」', 'err'); return; }
      act(function () { return run('mode', [m]); }, '已锁定「' + meta(m).name + '」，自动调频已关闭');
    });

    document.addEventListener('click', function (ev) {
      var tb = ev.target.closest ? ev.target.closest('[data-toggle]') : null;
      if (!tb) return;
      if (S.demo) { toast('只读预览：未检测到 KernelSU 桥接，无法执行操作', 'err'); return; }
      var key = tb.getAttribute('data-toggle');
      var current = tb.getAttribute('aria-checked') === 'true';
      var next = current ? 'off' : 'on';
      if (key === 'engine') {
        if (next === 'off') {
          confirmDialog('暂停调度服务？', '会停止守护进程并把各簇频率上限还原为本次开机的边界，重启后仍保持暂停，直到重新开启。').then(function (ok) {
            if (ok) act(function () { return run('engine', ['off']); }, '已暂停调度并还原开机频率');
          });
        } else {
          act(function () { return run('engine', ['on']); }, '调度服务已开启');
        }
        return;
      }
      if (key === 'auto') {
        act(function () { return run('auto', [next]); }, next === 'on' ? '自动调频已开启' : '自动调频已关闭');
        return;
      }
      if (C.FLAGS.indexOf(key) !== -1) {
        act(function () { return run('set', [key, next]); }, (next === 'on' ? '已开启' : '已关闭') + TOGGLE_NAMES[key]);
      }
    });

    $('screen-off').addEventListener('change', function (ev) {
      var v = ev.target.value;
      if (!C.validMode(v)) return;
      act(function () { return run('screen_off', [v]); }, '熄屏规则已设为「' + meta(v).name + '」');
    });

    $('page-apps').addEventListener('change', function (ev) {
      var sel = ev.target.closest ? ev.target.closest('select[data-rule-pkg]') : null;
      if (!sel) return;
      var pkg = sel.getAttribute('data-rule-pkg');
      var val = sel.value;
      var nextMode = val === '__none__' ? 'auto' : val;
      if (nextMode !== 'auto' && !C.validMode(nextMode)) return;
      act(function () { return run('rule', [pkg, nextMode]); },
        nextMode === 'auto' ? '已移除规则，恢复默认调度' : ('已为 ' + pkg + ' 绑定「' + meta(nextMode).name + '」'));
    });

    $('page-apps').addEventListener('click', function (ev) {
      var tab = ev.target.closest ? ev.target.closest('[data-apptab]') : null;
      if (tab) {
        S.appTab = tab.getAttribute('data-apptab');
        renderApps();
        return;
      }
      var del = ev.target.closest ? ev.target.closest('[data-del-game]') : null;
      if (del) {
        var pkg = del.getAttribute('data-del-game');
        confirmDialog('移出游戏名单？', '将从手动添加名单移除 ' + pkg + '，其分应用规则不受影响。').then(function (ok) {
          if (ok) act(function () { return run('delgame', [pkg]); }, '已移出自定义游戏');
        });
      }
    });

    $('app-search').addEventListener('input', function (ev) {
      S.search = ev.target.value || '';
      renderApps();
    });

    $('add-game-form').addEventListener('submit', function (ev) {
      ev.preventDefault();
      var pkg = $('game-pkg').value.trim();
      var name = $('game-name').value.trim();
      if (!C.validPackage(pkg)) { toast('包名格式不正确，例如 com.example.game', 'err'); return; }
      if (name.length > 32) { toast('显示名称最多 32 个字符', 'err'); return; }
      act(function () { return run('addgame', name ? [pkg, name] : [pkg]); }, '已加入游戏名单').then(function (ok) {
        if (ok) { $('game-pkg').value = ''; $('game-name').value = ''; }
      });
    });

    $('tuner-list').addEventListener('input', function (ev) {
      var inp = ev.target.closest ? ev.target.closest('input[data-tune]') : null;
      if (!inp) return;
      var key = inp.getAttribute('data-tune');
      var v = Number(inp.value);
      var metaT = null;
      for (var i = 0; i < TUNERS.length; i++) if (TUNERS[i].key === key) metaT = TUNERS[i];
      if (!metaT) return;
      $('tv-' + key).textContent = tuneDisplay(key, v);
      inp.style.setProperty('--fill', (((v - metaT.min) / (metaT.max - metaT.min)) * 100).toFixed(1) + '%');
    });

    $('tuner-list').addEventListener('change', function (ev) {
      var inp = ev.target.closest ? ev.target.closest('input[data-tune]') : null;
      if (!inp) return;
      var key = inp.getAttribute('data-tune');
      var v = Number(inp.value);
      act(function () { return run('tune', [key, v]); }, '已保存：' + tuneDisplay(key, v));
    });

    // 温度墙滑块
    $('tempwall-list').addEventListener('input', function (ev) {
      var inp = ev.target.closest ? ev.target.closest('input[data-tempwall]') : null;
      if (!inp) return;
      var key = inp.getAttribute('data-tempwall');
      var v = Number(inp.value);
      var metaW = null;
      for (var i = 0; i < TEMPWALLS.length; i++) if (TEMPWALLS[i].key === key) metaW = TEMPWALLS[i];
      if (!metaW) return;
      $('twv-' + key).textContent = v + '℃';
      inp.style.setProperty('--fill', (((v - metaW.min) / (metaW.max - metaW.min)) * 100).toFixed(1) + '%');
    });

    $('tempwall-list').addEventListener('change', function (ev) {
      var inp = ev.target.closest ? ev.target.closest('input[data-tempwall]') : null;
      if (!inp) return;
      var key = inp.getAttribute('data-tempwall');
      var v = Number(inp.value);
      var metaW = null;
      for (var i = 0; i < TEMPWALLS.length; i++) if (TEMPWALLS[i].key === key) metaW = TEMPWALLS[i];
      act(function () { return run('tempwall', [key, v]); }, '已保存：' + (metaW ? metaW.label : key) + ' = ' + v + '℃');
    });

    $('tempwall-reset').addEventListener('click', function () {
      if (S.demo) { toast('只读预览：未检测到 KernelSU 桥接，无法执行操作', 'err'); return; }
      act(function () { return run('tempwall', ['reset']); }, '温度墙已恢复默认 84/88/92/95℃');
    });

    // 线程调度：策略切换
    $('thread-strategy').addEventListener('click', function (ev) {
      var btn = ev.target.closest ? ev.target.closest('[data-tstrategy]') : null;
      if (!btn) return;
      var v = btn.getAttribute('data-tstrategy');
      if (v !== 'smart' && v !== 'prime') return;
      if (S.demo) { toast('只读预览：未检测到 KernelSU 桥接，无法执行操作', 'err'); return; }
      act(function () { return run('threads', ['strategy', v]); }, '线程策略已设为「' + (v === 'prime' ? '激进' : '智能') + '」');
    });

    // 屏幕超频：目标刷新率 / 自定义 Hz / SF 索引 / 恢复
    $('display-hz').addEventListener('change', function (ev) {
      var v = ev.target.value;
      if (v !== 'auto' && !/^\d+$/.test(v)) return;
      if (S.demo) { toast('只读预览：未检测到 KernelSU 桥接，无法执行操作', 'err'); return; }
      act(function () { return run('display', ['hz', v]); }, v === 'auto' ? '目标刷新率已设为自动' : '目标刷新率已设为 ' + v + ' Hz');
    });

    $('display-hz-apply').addEventListener('click', function () {
      var v = String($('display-hz-custom').value || '').trim();
      if (!/^\d{2,3}$/.test(v) || Number(v) < 24 || Number(v) > 300) { toast('请输入 24–300 之间的整数 Hz', 'err'); return; }
      if (S.demo) { toast('只读预览：未检测到 KernelSU 桥接，无法执行操作', 'err'); return; }
      act(function () { return run('display', ['hz', String(Number(v))]); }, '目标刷新率已设为 ' + Number(v) + ' Hz');
    });

    $('display-sf-apply').addEventListener('click', function () {
      var raw = String($('display-sf').value || '').trim().toLowerCase();
      var v = (raw === '' || raw === 'off') ? 'off' : raw;
      if (v !== 'off' && (!/^\d{1,2}$/.test(v) || Number(v) > 31)) { toast('SF 配置索引需为 off 或 0–31', 'err'); return; }
      if (S.demo) { toast('只读预览：未检测到 KernelSU 桥接，无法执行操作', 'err'); return; }
      act(function () { return run('display', ['sf', v]); }, v === 'off' ? '已关闭 SF backdoor' : 'SF 配置索引已设为 ' + v);
    });

    $('display-restore').addEventListener('click', function () {
      confirmDialog('恢复系统原刷新率？', '会关闭「屏幕超频」，并把 peak_refresh_rate / min_refresh_rate 还原为首次接管前的系统原值。').then(function (ok) {
        if (ok) act(function () { return run('display', ['restore']); }, '已恢复系统原刷新率并关闭屏幕超频');
      });
    });

    $('btn-restore').addEventListener('click', function () {
      confirmDialog('恢复开机频率？', '将停止调度引擎、把各簇上下限写回本次开机接管前的数值，并暂停「调度服务」。').then(function (ok) {
        if (ok) act(function () { return run('engine', ['off']); }, '已恢复开机频率并暂停调度');
      });
    });

    $('btn-diag').addEventListener('click', function () {
      if (S.demo) { toast('只读预览', 'info'); return; }
      act(function () { return Promise.all([run('diag'), run('logs', [80])]).then(function (r) {
        S.diag = C.parseDiag(r[0].stdout); S.logs = C.parseLogs(r[1].stdout);
      }); }, '体检完成').then(function () { renderDiag(); });
    });

    $('btn-soc-redetect').addEventListener('click', function () {
      if (S.demo) { toast('只读预览', 'info'); return; }
      act(function () { return run('redetect'); }, function (r) {
        var p = String((r && r.stdout) || '').trim().split('\t');
        return '已重新识别并应用：' + (p[2] || 'SoC') + ' · ' + (p[4] || '');
      });
    });

    $('btn-backup').addEventListener('click', function () {
      if (S.demo) { toast('只读预览', 'info'); return; }
      run('backup').then(function (r) {
        var p = r.stdout.trim().split('\t');
        toast('已导出备份：' + (p[2] || 'Download/liuguang_perf_backup.conf'), 'ok');
      }).catch(function (err) { toast(err.message || String(err), 'err'); });
    });

    $('btn-import').addEventListener('click', function () {
      confirmDialog('导入配置备份？', '将用 Download/liuguang_perf_backup.conf 中的内容覆盖开关、调参、全部分应用规则和自定义游戏名单。').then(function (ok) {
        if (ok) act(function () { return run('import'); }, '配置已从备份导入');
      });
    });

    $('btn-exportlog').addEventListener('click', function () {
      act(function () { return run('exportlog'); }, function (r) {
        var out = (r && r.stdout) || '';
        var lines = out.split('\n');
        var p = '';
        for (var i = 0; i < lines.length; i++) {
          var parts = lines[i].split('\t');
          if (parts[0] === 'ok' && parts[2]) p = parts[2];
        }
        var name = p ? p.split('/').pop() : '';
        return name ? ('日志已导出：Download/' + name) : '日志已导出到 Download';
      });
    });

    $('btn-clearlog').addEventListener('click', function () {
      confirmDialog('清空运行日志？', '只清除 /data/adb/liuguang_perf/logs/control.log，不影响任何配置。').then(function (ok) {
        if (ok) act(function () { return run('clearlog'); }, '日志已清空');
      });
    });

    window.addEventListener('resize', function () { drawChart(); });
  }

  // ---------- 轮询 ----------
  async function poll() {
    if (!S.bridge || S.demo || S.busy) return;
    try {
      await loadSnapshot();
      var st = S.snap.state;
      if (st) pushChart({ ts: Math.floor(Date.now() / 1000), load: st.load, temp: st.temp });
      if (!S.status.version) await loadStatus();
      updateOverview();
    } catch (err) {
      setConn('err', '读取实时状态失败：' + (err && err.message ? err.message : String(err)));
    }
  }

  // ---------- 只读演示数据 ----------
  function initDemo() {
    S.demo = true;
    S.bridge = false;
    setConn('demo', '未检测到 KernelSU WebUI 桥接 · 当前为只读预览（示例数据）');
    S.status = {
      version: 'v1.3.4', soc: 'sdm8g3', soc_source: 'topology', profile_rows: '20',
      soc_strategy: 'table', soc_topology: '2:2270000:3:3150000:2:2960000:1:3300000:', policy_count: '4', daemon: 'running',
      enabled: 'on', mode: 'performance', want: 'performance', applied_pct: '100', thermal_level: '0',
      auto: 'on', burst: 'on', battery_guard: 'on', thermal_guard: 'on', manual_mode: 'performance',
      screen_off_mode: 'powersave', heartbeat: '0', now: '0',
      tempwall: 'off', tempwall_l1: '84', tempwall_l2: '88', tempwall_l3: '92', tempwall_l4: '95',
      cfb_unlock: 'on', cfb_present: '0', cfb_state: '',
      mi_unlock: 'on', mi_present: '1', mi_migt: '1', mi_perfmgr: '1', mi_pf_state: '0', mi_active: '1',
      mi_thermal_present: '1', mi_thermal_state: 'active',
      threads: 'off', threads_strategy: 'smart', threads_bound: '0', threads_pkg: '-', threads_supported: '1',
      display_oc: 'off', display_hz: 'auto', display_pin: 'on', display_sf: 'off',
      display_modes: '60 90 120', display_stock_max: '120', display_target: '120', display_peak: '120', display_min: '60',
      display_oc_now: '0', display_sf_state: 'off'
    };
    S.snap = {
      state: { mode: 'performance', want: 'performance', fg: 'com.tencent.tmgp.sgame', screen: 'awake', load: 46, temp: 43, batt: 76, charging: 0, level: 0, btemp: 35, daemon: 'running' },
      clusters: [
        { id: 'policy0', cur: 1681610, min: 300000, max: 1681610, hwmax: 2270000, nr: 2 },
        { id: 'policy2', cur: 2333511, min: 400000, max: 2333511, hwmax: 3150000, nr: 3 },
        { id: 'policy5', cur: 2192760, min: 400000, max: 2192760, hwmax: 2960000, nr: 2 },
        { id: 'policy7', cur: 2444631, min: 500000, max: 2444631, hwmax: 3300000, nr: 1 }
      ]
    };
    var now = Math.floor(Date.now() / 1000);
    S.chart = [];
    for (var i = 47; i >= 0; i--) {
      S.chart.push({
        ts: now - i * 6,
        load: Math.max(4, Math.round(42 + 22 * Math.sin(i / 4.2) + (i % 4) * 3)),
        temp: Math.round(41 + 5 * Math.sin(i / 7) + i * 0.06)
      });
    }
    S.rules = [{ pkg: 'com.tencent.tmgp.sgame', mode: 'crazy', label: '王者荣耀' }, { pkg: 'com.example.reader', mode: 'balance', label: '阅读器' }];
    S.games = [
      ['com.tencent.tmgp.sgame', '王者荣耀'], ['com.tencent.tmgp.pubgmhd', '和平精英'], ['com.tencent.tmgp.dfm', '三角洲行动'],
      ['com.miHoYo.Yuanshen', '原神'], ['com.miHoYo.hkrpg', '崩坏：星穹铁道'], ['com.miHoYo.Nap', '绝区零'],
      ['com.netease.party', '蛋仔派对'], ['com.netease.nshm', '逆水寒手游'], ['com.kurogame.mingchao', '鸣潮'],
      ['com.hypergryph.arknights', '明日方舟'], ['com.mojang.minecraftpe', '我的世界'], ['com.example.customgame', '自定义游戏']
    ].map(function (x, idx) { return { pkg: x[0], name: x[1], custom: idx === 11 }; });
    S.installed = [
      { pkg: 'com.tencent.mm', label: '' }, { pkg: 'com.ss.android.ugc.aweme', label: '' }, { pkg: 'com.eg.android.AlipayGphone', label: '' },
      { pkg: 'com.tencent.tmgp.sgame', label: '王者荣耀' }, { pkg: 'com.example.reader', label: '' }, { pkg: 'com.android.chrome', label: '' }
    ];
    S.caps = {
      rows: [
        ['powersave', 0, 680, 2270], ['powersave', 1, 940, 3150], ['powersave', 2, 890, 2960], ['powersave', 3, 990, 3300],
        ['balance', 0, 792, 2270], ['balance', 1, 1100, 3150], ['balance', 2, 1033, 2960], ['balance', 3, 1152, 3300],
        ['performance', 0, 1681, 2270], ['performance', 1, 2333, 3150], ['performance', 2, 2192, 2960], ['performance', 3, 2444, 3300],
        ['fast', 0, 2005, 2270], ['fast', 1, 2782, 3150], ['fast', 2, 2614, 2960], ['fast', 3, 2915, 3300],
        ['crazy', 0, 0, 2270], ['crazy', 1, 0, 3150], ['crazy', 2, 0, 2960], ['crazy', 3, 0, 3300]
      ].map(function (r) { return { mode: r[0], cluster: r[1], mhz: r[2], typical: r[3] }; }),
      gen: {}
    };
    S.tunables = { load_hi: 75, load_mid: 40, load_low: 25, idle_ticks: 6, batt_low: 15, burst_sec: 8 };
    S.diag = [
      { level: 'ok', item: '调度引擎', detail: '守护进程运行中，心跳 1 秒前' },
      { level: 'ok', item: 'SoC 功耗模型', detail: 'sdm8g3（来源 topology，策略表 20 行）' },
      { level: 'ok', item: 'CPUFreq 节点', detail: '自动识别 4 个 policy（2核@2270MHz、3核@3150MHz、2核@2960MHz、1核@3300MHz），上限节点全部可写' },
      { level: 'ok', item: 'CPU 策略', detail: '策略表驱动（运行期簇布局与 sdm8g3 配置一致，按真实 OPP 选频）' },
      { level: 'ok', item: '温度热区', detail: '匹配到 3 个 CPU/SoC 热区（共 9 个热区）' },
      { level: 'ok', item: '电池节点', detail: '电量 / 状态节点可读，低电量守护可用' },
      { level: 'ok', item: '前台识别', detail: 'top-app cpuset 可读，3 秒级识别游戏与规则应用' },
      { level: 'ok', item: '开机频率快照', detail: '已记录 4 个簇的开机边界，可随时还原' },
      { level: 'ok', item: '配置文件', detail: '规则与自定义名单格式正常' },
      { level: 'ok', item: '备份目录', detail: '/sdcard/Download 可写' }
    ];
    S.logs = [
      { time: '2027-01-01 14:30:02', level: 'info', tag: 'boot', msg: '初始化完成：SoC=sdm8g3（topology），策略表 20 行，策略 table' },
      { time: '2027-01-01 14:30:05', level: 'info', tag: 'engine', msg: '引擎启动：应用 performance（自动调频(负载 0%)；前台 com.android.launcher3，温度 38℃，温控 L0）' },
      { time: '2027-01-01 14:32:18', level: 'info', tag: 'engine', msg: '模式切换 performance -> fast（自动调频(负载 82%)；前台 com.tencent.tmgp.sgame，负载 82%，温度 47℃，温控 L0）' },
      { time: '2027-01-01 14:32:20', level: 'info', tag: 'engine', msg: '启动爆发：com.tencent.tmgp.sgame 先用 狂暴 8 秒（基础 极速）' },
      { time: '2027-01-01 14:32:28', level: 'info', tag: 'engine', msg: '模式切换 fast -> crazy（分应用规则(com.tencent.tmgp.sgame)）；前台 com.tencent.tmgp.sgame' },
      { time: '2027-01-01 14:41:10', level: 'warn', tag: 'engine', msg: '温控档位 L1：crazy 上限系数 95%（温度 84℃）' }
    ];
    S.device = [
      { section: 'device', label: '品牌', value: 'DemoBrand' }, { section: 'device', label: '机型', value: 'DemoPhone' },
      { section: 'device', label: '系统', value: 'Android 16（SDK 36）' }, { section: 'device', label: '内核', value: '6.1.75-android15' },
      { section: 'device', label: '架构', value: 'arm64-v8a' }, { section: 'device', label: '平台', value: 'pineapple / SM8650' },
      { section: 'device', label: 'SoC 配置', value: 'sdm8g3（topology）' }, { section: 'device', label: '应用策略', value: 'table（策略表）' },
      { section: 'device', label: '内存', value: '12288 MB' },
      { section: 'module', label: '版本', value: 'v1.3.4' }, { section: 'module', label: '模块 ID', value: 'liuguang_perf' }
    ];
    setPage(PAGE_META[location.hash.replace('#', '')] ? location.hash.replace('#', '') : 'overview');
  }

  // ---------- 启动 ----------
  async function boot() {
    try {
      var savedTheme = localStorage.getItem('lg-theme');
      if (savedTheme === 'light' || savedTheme === 'dark') document.documentElement.setAttribute('data-theme', savedTheme);
    } catch (_) { /* ignore */ }
    bindEvents();
    buildStatic();

    var hashPage = location.hash.replace('#', '');
    if (!PAGE_META[hashPage]) hashPage = 'overview';

    if (!bridgeAvailable()) {
      initDemo();
      return;
    }
    S.bridge = true;
    try {
      await loadStatus();
      // 预加载名单与规则，让总览的前台应用也能显示中文名
      try {
        var pre = await Promise.all([run('games'), run('rules')]);
        S.games = C.parseGames(pre[0].stdout);
        S.rules = C.parseRules(pre[1].stdout);
      } catch (_) { /* 名单读取失败不影响主流程 */ }
      try { await loadSnapshot(); } catch (_) { /* 首拍可能尚未完成 */ }
      setPage(hashPage);
      await ensurePageData(S.page, false);
      renderPage(S.page);
      updateOverview();
      S.pollTimer = setInterval(poll, 2000);
    } catch (err) {
      setConn('err', '无法连接模块后端：' + (err && err.message ? err.message : String(err)));
      $('hero-desc').textContent = '请确认模块已安装并授权 Root，然后点击右上角刷新。';
    }
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot);
  else boot();
})();
