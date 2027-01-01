/* 流光 · 性能调度 —— WebUI <-> 后端桥接与解析层（独立实现）
 * 同时导出为 window.LGCore 与 module.exports，便于 node 离线单测。
 */
(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.LGCore = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  const CONTROL = '/data/adb/modules/liuguang_perf/script/control.sh';
  const MODES = ['powersave', 'balance', 'performance', 'fast', 'crazy'];
  const FLAGS = ['burst', 'battery_guard', 'thermal_guard', 'threads', 'display_oc', 'display_pin', 'tempwall', 'cfb_unlock', 'mi_unlock'];
  const TUNE_KEYS = ['load_hi', 'load_mid', 'load_low', 'idle_ticks', 'batt_low', 'burst_sec'];
  let seq = 0;

  function quote(value) {
    return "'" + String(value).replace(/'/g, "'\\''") + "'";
  }

  function validMode(v) {
    return typeof v === 'string' && MODES.indexOf(v) !== -1;
  }

  function validPackage(v) {
    if (typeof v !== 'string' || v.length < 3 || v.length > 128) return false;
    if (!/^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/.test(v)) return false;
    return true;
  }

  function validOnOff(v) {
    return v === 'on' || v === 'off';
  }

  function validUint(v, lo, hi) {
    if (!/^\d{1,4}$/.test(String(v))) return false;
    const n = Number(v);
    return Number.isSafeInteger(n) && n >= lo && n <= hi;
  }

  // 构造实际交给 KernelSU exec 的命令字符串；所有参数在这里白名单校验并单引号转义。
  function command(action, args) {
    args = args || [];
    if (!Array.isArray(args)) throw new Error('参数格式无效');
    const base = 'sh ' + quote(CONTROL) + ' ';
    const fixed = ['status', 'snapshot', 'rules', 'games', 'installed', 'caps',
      'tunables', 'diag', 'device', 'backup', 'import', 'clearlog', 'exportlog', 'redetect'];
    if (fixed.indexOf(action) !== -1) {
      if (args.length !== 0) throw new Error('该指令不接受参数');
      return base + action;
    }
    if (action === 'history' || action === 'logs') {
      if (args.length > 1) throw new Error('参数过多');
      let n = args.length ? Number(args[0]) : (action === 'history' ? 180 : 80);
      if (!Number.isSafeInteger(n) || n < 1) n = action === 'history' ? 180 : 80;
      const max = action === 'history' ? 240 : 200;
      if (n > max) n = max;
      return base + action + ' ' + n;
    }
    if (action === 'mode') {
      if (args.length !== 1 || !validMode(args[0])) throw new Error('无效的模式名');
      return base + 'mode ' + quote(args[0]);
    }
    if (action === 'screen_off') {
      if (args.length !== 1 || ['powersave', 'balance', 'performance'].indexOf(args[0]) === -1) {
        throw new Error('熄屏规则仅支持 powersave / balance / performance');
      }
      return base + 'screen_off ' + quote(args[0]);
    }
    if (action === 'auto' || action === 'engine') {
      if (args.length !== 1 || !validOnOff(args[0])) throw new Error('开关值只能是 on / off');
      return base + action + ' ' + args[0];
    }
    if (action === 'set') {
      if (args.length !== 2 || FLAGS.indexOf(args[0]) === -1) throw new Error('未知开关');
      if (!validOnOff(args[1])) throw new Error('开关值只能是 on / off');
      return base + 'set ' + args[0] + ' ' + args[1];
    }
    if (action === 'rule') {
      if (args.length !== 2 || !validPackage(args[0])) throw new Error('无效的包名');
      if (args[1] !== 'auto' && !validMode(args[1])) throw new Error('无效的模式名');
      return base + 'rule ' + quote(args[0]) + ' ' + quote(args[1]);
    }
    if (action === 'addgame') {
      if (args.length < 1 || args.length > 2 || !validPackage(args[0])) throw new Error('无效的包名');
      let name = args.length === 2 ? String(args[1]) : '';
      name = name.replace(/[\r\n\t]/g, ' ').trim();
      if (name.length > 48) throw new Error('显示名称过长（最多 48 个字符）');
      return base + 'addgame ' + quote(args[0]) + (name ? ' ' + quote(name) : '');
    }
    if (action === 'delgame') {
      if (args.length !== 1 || !validPackage(args[0])) throw new Error('无效的包名');
      return base + 'delgame ' + quote(args[0]);
    }
    if (action === 'tune') {
      if (args.length !== 2 || TUNE_KEYS.indexOf(args[0]) === -1) throw new Error('未知调参项');
      if (!validUint(args[1], 0, 999)) throw new Error('无效的数值');
      return base + 'tune ' + args[0] + ' ' + String(Number(args[1]));
    }
    if (action === 'tempwall') {
      if (args.length === 1 && args[0] === 'reset') return base + 'tempwall reset';
      if (args.length === 2 && ['l1', 'l2', 'l3', 'l4'].indexOf(args[0]) !== -1) {
        if (!validUint(args[1], 30, 110)) throw new Error('温度需在 30–110℃ 之间');
        return base + 'tempwall ' + args[0] + ' ' + String(Number(args[1]));
      }
      throw new Error('无效的温度墙指令');
    }
    if (action === 'threads') {
      if (args.length === 1 && (args[0] === 'on' || args[0] === 'off' || args[0] === 'clear' || args[0] === 'info')) {
        return base + 'threads ' + args[0];
      }
      if (args.length === 2 && args[0] === 'strategy' && (args[1] === 'smart' || args[1] === 'prime')) {
        return base + 'threads strategy ' + args[1];
      }
      throw new Error('无效的线程调度指令');
    }
    if (action === 'display') {
      if (args.length === 1 && (args[0] === 'info' || args[0] === 'restore' || args[0] === 'detect')) {
        return base + 'display ' + args[0];
      }
      if (args.length === 2 && args[0] === 'hz') {
        if (args[1] === 'auto') return base + 'display hz auto';
        if (!validUint(args[1], 24, 300)) throw new Error('刷新率需在 24–300 Hz 之间');
        return base + 'display hz ' + String(Number(args[1]));
      }
      if (args.length === 2 && args[0] === 'sf') {
        if (args[1] === 'off') return base + 'display sf off';
        if (!validUint(args[1], 0, 31)) throw new Error('SF 配置索引需在 0–31 之间');
        return base + 'display sf ' + String(Number(args[1]));
      }
      if (args.length === 2 && args[0] === 'pin') {
        if (!validOnOff(args[1])) throw new Error('开关值只能是 on / off');
        return base + 'display pin ' + args[1];
      }
      throw new Error('无效的屏幕超频指令');
    }
    if (action === 'logline') {
      if (args.length !== 3) throw new Error('日志参数不足');
      const level = String(args[0]);
      const tag = String(args[1]);
      const msg = String(args[2]).replace(/[\r\n\t]/g, ' ').trim();
      if (['info', 'warn', 'error'].indexOf(level) === -1) throw new Error('无效日志级别');
      if (!/^[a-z0-9_.-]{1,24}$/.test(tag)) throw new Error('无效日志标签');
      if (!msg) throw new Error('日志内容为空');
      return base + 'logline ' + quote(level) + ' ' + quote(tag) + ' ' + quote(msg.slice(0, 200));
    }
    throw new Error('未知指令：' + action);
  }

  // KernelSU 官方 callback 桥接：ksu.exec(cmd, optionsJson, callbackName)。
  function exec(host, cmd, timeoutMs) {
    return new Promise(function (resolve, reject) {
      if (!host || !host.ksu || typeof host.ksu.exec !== 'function') {
        return reject(new Error('未检测到 KernelSU WebUI 桥接'));
      }
      const name = '__lg_exec_' + Date.now() + '_' + (seq++);
      let timer = null;
      const cleanup = function () {
        if (timer) clearTimeout(timer);
        try { delete host[name]; } catch (_) { host[name] = undefined; }
      };
      host[name] = function (errno, stdout, stderr) {
        cleanup();
        const code = Number(errno);
        if (!Number.isFinite(code) || code !== 0) {
          const error = new Error(String(stderr || stdout || '后端执行失败').trim());
          error.errno = errno;
          reject(error);
        } else {
          resolve({ errno: code, stdout: String(stdout || ''), stderr: String(stderr || '') });
        }
      };
      timer = setTimeout(function () {
        cleanup();
        reject(new Error('桥接响应超时，执行结果未知，请刷新核实'));
      }, timeoutMs || 25000);
      try {
        host.ksu.exec(cmd, JSON.stringify({}), name);
      } catch (error) {
        cleanup();
        reject(error);
      }
    });
  }

  function lines(text) {
    return String(text || '').split(/\r?\n/).filter(function (l) { return l.length > 0; });
  }

  function int(v, fallback) {
    const n = Number(v);
    return Number.isFinite(n) ? Math.round(n) : fallback;
  }

  function parseKv(text) {
    const out = Object.create(null);
    lines(text).forEach(function (line) {
      const i = line.indexOf('\t');
      if (i <= 0) return;
      out[line.slice(0, i)] = line.slice(i + 1);
    });
    return out;
  }

  // snapshot：s|k=v|... + c|policy|cur|min|max|hwmax|nr
  function parseSnapshot(text) {
    const state = {};
    const clusters = [];
    const seen = {};
    lines(text).forEach(function (line) {
      const p = line.split('|');
      if (p[0] === 's') {
        for (let i = 1; i < p.length; i++) {
          const eq = p[i].indexOf('=');
          if (eq <= 0) continue;
          state[p[i].slice(0, eq)] = p[i].slice(eq + 1);
        }
      } else if (p[0] === 'c' && p.length === 7 && !seen[p[1]]) {
        if (!/^policy\d+$/.test(p[1])) return;
        const nums = [p[2], p[3], p[4], p[5], p[6]].map(function (x) { return int(x, NaN); });
        if (nums.some(function (n) { return !Number.isFinite(n) || n < 0; })) return;
        if (nums[1] > nums[2] || nums[4] < 1) return;
        seen[p[1]] = 1;
        clusters.push({ id: p[1], cur: nums[0], min: nums[1], max: nums[2], hwmax: nums[3], nr: nums[4] });
      }
    });
    const clean = {
      mode: validMode(state.mode) ? state.mode : 'performance',
      want: validMode(state.want) ? state.want : '',
      fg: state.fg || 'none',
      screen: state.screen === 'asleep' ? 'asleep' : 'awake',
      load: Math.max(0, Math.min(100, int(state.load, 0))),
      temp: Math.max(0, int(state.temp, 0)),
      batt: Math.max(0, Math.min(100, int(state.batt, 0))),
      charging: state.charging === '1' ? 1 : 0,
      level: Math.max(0, Math.min(4, int(state.level, 0))),
      btemp: Math.max(0, int(state.btemp, 0)),
      daemon: state.daemon === 'running' ? 'running' : 'stopped'
    };
    return { state: clean, clusters: clusters };
  }

  function parseHistory(text) {
    const out = [];
    lines(text).forEach(function (line) {
      const p = line.split('\t');
      if (p[0] !== 'h' || p.length < 7) return;
      const ts = int(p[1], 0);
      const load = int(p[2], 0);
      const temp = int(p[3], 0);
      if (ts <= 0) return;
      out.push({ ts: ts, load: Math.max(0, Math.min(100, load)), temp: temp,
        batt: int(p[4], 0), mode: validMode(p[5]) ? p[5] : '', level: int(p[6], 0) });
    });
    return out;
  }

  function parseRules(text) {
    const out = [];
    const seen = {};
    lines(text).forEach(function (line) {
      const p = line.split('\t');
      if (p[0] !== 'r' || p.length < 3) return;
      if (!validPackage(p[1]) || !validMode(p[2]) || seen[p[1]]) return;
      seen[p[1]] = 1;
      out.push({ pkg: p[1], mode: p[2], label: (p[3] || '').trim() || p[1] });
    });
    return out;
  }

  function parseGames(text) {
    const out = [];
    const seen = {};
    lines(text).forEach(function (line) {
      const p = line.split('\t');
      if (p[0] !== 'g' || p.length < 3) return;
      if (!validPackage(p[1]) || seen[p[1]]) return;
      seen[p[1]] = 1;
      out.push({ pkg: p[1], name: (p[2] || '').trim() || p[1], custom: p[3] === 'custom' });
    });
    return out;
  }

  function parseInstalled(text) {
    const out = [];
    const seen = {};
    lines(text).forEach(function (line) {
      const p = line.split('\t');
      if (p[0] !== 'i' || p.length < 2) return;
      if (!validPackage(p[1]) || seen[p[1]]) return;
      seen[p[1]] = 1;
      out.push({ pkg: p[1], label: (p[2] || '').trim() });
    });
    return out;
  }

  function parseCaps(text) {
    const rows = [];
    const gen = {};
    lines(text).forEach(function (line) {
      const p = line.split('\t');
      if (p[0] === 'cap' && p.length >= 5) {
        if (!validMode(p[1])) return;
        const cluster = int(p[2], -1);
        const mhz = int(p[3], -1);
        const typical = int(p[4], 0);
        if (cluster < 0 || mhz < 0) return;
        rows.push({ mode: p[1], cluster: cluster, mhz: mhz, typical: typical });
      } else if (p[0] === 'gen' && p.length >= 3) {
        if (!validMode(p[1])) return;
        const pct = int(p[2], -1);
        if (pct > 0 && pct <= 100) gen[p[1]] = pct;
      }
    });
    return { rows: rows, gen: gen };
  }

  function parseTunables(text) {
    const out = {};
    lines(text).forEach(function (line) {
      const p = line.split('\t');
      if (p[0] !== 't' || p.length < 3) return;
      if (TUNE_KEYS.indexOf(p[1]) === -1) return;
      const n = int(p[2], NaN);
      if (Number.isFinite(n)) out[p[1]] = n;
    });
    return out;
  }

  function parseDiag(text) {
    const out = [];
    lines(text).forEach(function (line) {
      const p = line.split('\t');
      if (p[0] !== 'd' || p.length < 3) return;
      const level = ['ok', 'warn', 'fail'].indexOf(p[1]) !== -1 ? p[1] : 'warn';
      out.push({ level: level, item: p[2] || '', detail: p.slice(3).join('\t') });
    });
    return out;
  }

  function parseLogs(text) {
    const out = [];
    lines(text).forEach(function (line) {
      const p = line.split('\t');
      if (p[0] !== 'l' || p.length < 4) return;
      const level = ['info', 'warn', 'error'].indexOf(p[2]) !== -1 ? p[2] : 'info';
      out.push({ time: p[1] || '', level: level, tag: p[3] || '-', msg: p.slice(4).join('\t') });
    });
    return out;
  }

  function parseDevice(text) {
    const out = [];
    lines(text).forEach(function (line) {
      const p = line.split('\t');
      if (p[0] !== 'kv' || p.length < 4) return;
      if (!/^[a-z]+$/.test(p[1])) return;
      out.push({ section: p[1], label: p[2] || '', value: p.slice(3).join('\t') });
    });
    return out;
  }

  // 温度统一成摄氏度（与后端 norm_temp 相同口径）。
  function normTemp(raw) {
    let v = Number(raw);
    if (!Number.isFinite(v)) return 0;
    v = Math.abs(Math.round(v));
    if (v >= 10000) return Math.round(v / 1000);
    if (v >= 1000) return Math.round(v / 100);
    if (v >= 200) return Math.round(v / 10);
    return v;
  }

  function khzText(khz) {
    const n = Number(khz);
    if (!Number.isFinite(n) || n <= 0) return '—';
    const mhz = n / 1000;
    return mhz >= 1000 ? (mhz / 1000).toFixed(2) + ' GHz' : Math.round(mhz) + ' MHz';
  }

  function mhzText(mhz) {
    const n = Number(mhz);
    if (!Number.isFinite(n) || n <= 0) return 'MAX';
    return n >= 1000 ? (n / 1000).toFixed(2) + ' GHz' : Math.round(n) + ' MHz';
  }

  // 温控档位对应百分比（与后端 level_pct 一致）。
  function thermalPct(mode, level) {
    if (!level) return 100;
    if (mode === 'crazy') return [100, 95, 88, 78, 60][level] || 100;
    if (mode === 'performance' || mode === 'fast') return [100, 90, 80, 70, 55][level] || 100;
    return [100, 85, 70, 55, 40][level] || 100;
  }

  return {
    CONTROL: CONTROL, MODES: MODES, FLAGS: FLAGS, TUNE_KEYS: TUNE_KEYS,
    quote: quote, validMode: validMode, validPackage: validPackage, validOnOff: validOnOff,
    command: command, exec: exec,
    parseKv: parseKv, parseSnapshot: parseSnapshot, parseHistory: parseHistory,
    parseRules: parseRules, parseGames: parseGames, parseInstalled: parseInstalled,
    parseCaps: parseCaps, parseTunables: parseTunables, parseDiag: parseDiag,
    parseLogs: parseLogs, parseDevice: parseDevice,
    normTemp: normTemp, khzText: khzText, mhzText: mhzText, thermalPct: thermalPct
  };
});
