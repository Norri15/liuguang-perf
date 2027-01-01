#!/system/bin/sh
# 流光 · 性能调度 —— 屏幕超频 / 高刷锁定
#
# 机制：
#   * 从 sysfs（fb modes / display modes / drm modes）与 dumpsys display 收集面板声明的刷新率档位；
#   * 写入 Android 系统设置 peak_refresh_rate（解锁上限）与 min_refresh_rate（钉住下限）；
#   * 可选调用 SurfaceFlinger 1035 backdoor（display 配置索引，dfps 同款思路）；
#   * 目标刷新率高于面板声明最高档时记为「超频」，但不修改 dtbo / 面板时序——
#     能否真正跑到该频率取决于内核与面板是否提供该档位，写入后回读 settings 验证，
#     实际是否生效以系统读回的刷新率为准，不伪造成功；
#   * 首次接管前快照系统原值，restore 时还原；熄屏 / 重新亮屏后若被系统改回可再次 ensure。

. "$(dirname "$0")/common.sh"

DISPLAY_MODES=$STATE/display_modes
DISPLAY_STOCK=$STATE/display_stock_max
DISPLAY_ORIG=$STATE/display_orig.tsv
DISPLAY_INFO=$STATE/display_info
TAG=display

display_supported() { command -v settings >/dev/null 2>&1; }

valid_hz() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge 24 ] 2>/dev/null && [ "$1" -le 300 ] 2>/dev/null
}

# 把 120 / 120.00001 / 59.94 之类的值四舍五入为整数 Hz
hz_num() {
    hn_v=$1
    hn_v=${hn_v#-}
    case "$hn_v" in ''|*[!0-9.]*) printf '0'; return ;; esac
    hn_i=${hn_v%%.*}
    case "$hn_i" in ''|*[!0-9]*) hn_i=0 ;; esac
    hn_f=
    case "$hn_v" in *.*) hn_f=${hn_v#*.} ;; esac
    hn_c=0
    if [ -n "$hn_f" ]; then
        hn_rest=${hn_f#?}
        hn_c=${hn_f%"$hn_rest"}
        case "$hn_c" in ''|*[!0-9]*) hn_c=0 ;; esac
    fi
    if [ "$hn_c" -ge 5 ] 2>/dev/null; then hn_i=$((hn_i + 1)); fi
    printf '%s' "$hn_i"
}

display_get() { # key
    display_supported || return 1
    settings get system "$1" 2>/dev/null | tr -d '\r\n '
}

# 写入并回读校验；部分 ROM 只接受浮点写法（如 120.0），整数回读不符时补写一次浮点
display_put() { # key hz
    display_supported || return 1
    dp_key=$1 dp_hz=$2
    settings put system "$dp_key" "$dp_hz" >/dev/null 2>&1 || return 1
    dp_rb=$(display_get "$dp_key" 2>/dev/null)
    [ "$(hz_num "$dp_rb")" = "$dp_hz" ] && return 0
    settings put system "$dp_key" "${dp_hz}.0" >/dev/null 2>&1 || return 1
    dp_rb=$(display_get "$dp_key" 2>/dev/null)
    [ "$(hz_num "$dp_rb")" = "$dp_hz" ] && return 0
    return 1
}

display_add_candidate() { # tmpfile value
    dac_v=$2
    case "$dac_v" in ''|*[!0-9]*) return 0 ;; esac
    [ "$dac_v" -ge 20 ] 2>/dev/null && [ "$dac_v" -le 300 ] 2>/dev/null || return 0
    printf '%s\n' "$dac_v" >> "$1" 2>/dev/null
}

# 收集面板刷新率档位 → STATE/display_modes（升序去重串）与 STATE/display_stock_max
display_detect_modes() {
    dd_tmp=$STATE/.display_modes.$$
    : > "$dd_tmp" 2>/dev/null || return 1

    # sysfs：fb0 modes（如 U:1080x2400p-90）、MTK display modes（1080x2400@60）、drm modes（带 @/p- 时）
    for dd_f in "$SYSFS"/class/graphics/fb*/modes "$SYSFS"/class/display/modes \
                "$SYSFS"/class/drm/card*/card*-*/modes "$SYSFS"/class/drm/card*/modes; do
        [ -r "$dd_f" ] || continue
        while IFS= read -r dd_line || [ -n "$dd_line" ]; do
            dd_n=$(printf '%s\n' "$dd_line" | sed -n 's/.*p-\([0-9][0-9]*\).*/\1/p; s/.*@\([0-9][0-9]*\).*/\1/p; s/.*-\([0-9][0-9]*\)$/\1/p' | head -n 1)
            display_add_candidate "$dd_tmp" "$dd_n"
        done < "$dd_f"
    done

    # dumpsys display：supportedModes=[{id=1, ..., fps=60.000004, ...}, ...]
    if command -v dumpsys >/dev/null 2>&1; then
        dumpsys display 2>/dev/null | tr ',{}[]' '\n\n\n\n\n' | grep -F 'fps=' 2>/dev/null | while IFS= read -r dd_tok; do
            dd_n=$(printf '%s\n' "$dd_tok" | sed -n 's/.*fps=\([0-9][0-9]*\).*/\1/p')
            [ -n "$dd_n" ] && printf '%s\n' "$dd_n" >> "$dd_tmp" 2>/dev/null
        done
    fi

    dd_list=
    if [ -s "$dd_tmp" ]; then
        dd_list=$(sort -n -u "$dd_tmp" | while IFS= read -r dd_v; do printf '%s ' "$dd_v"; done)
        dd_list=${dd_list% }
    fi
    rm -f "$dd_tmp" 2>/dev/null
    printf '%s\n' "$dd_list" > "$DISPLAY_MODES" 2>/dev/null
    dd_max=${dd_list##* }
    case "$dd_max" in ''|*[!0-9]*) dd_max=0 ;; esac
    printf '%s\n' "$dd_max" > "$DISPLAY_STOCK" 2>/dev/null
    return 0
}

# 依据当前状态/配置重写 display_info
display_info_fill() { # state sf
    dif_state=$1 dif_sf=$2
    dif_stock=$(cat "$DISPLAY_STOCK" 2>/dev/null)
    case "$dif_stock" in ''|*[!0-9]*) dif_stock=0 ;; esac
    dif_hz=$(conf_get display_hz auto)
    case "$dif_hz" in auto|''|*[!0-9]*) dif_target=$dif_stock ;; *) dif_target=$dif_hz ;; esac
    dif_peak=0 dif_min=0
    if display_supported; then
        dif_peak=$(hz_num "$(display_get peak_refresh_rate 2>/dev/null)")
        dif_min=$(hz_num "$(display_get min_refresh_rate 2>/dev/null)")
    fi
    dif_oc=0
    if [ "$dif_stock" -gt 0 ] 2>/dev/null && [ "$dif_target" -gt "$dif_stock" ] 2>/dev/null; then dif_oc=1; fi
    {
        printf 'stock=%s\n' "$dif_stock"
        printf 'target=%s\n' "$dif_target"
        printf 'peak=%s\n' "$dif_peak"
        printf 'min=%s\n' "$dif_min"
        printf 'sf=%s\n' "$dif_sf"
        printf 'oc=%s\n' "$dif_oc"
        printf 'state=%s\n' "$dif_state"
        printf 'ts=%s\n' "$(now_epoch)"
    } > "$DISPLAY_INFO.tmp" 2>/dev/null && mv -f "$DISPLAY_INFO.tmp" "$DISPLAY_INFO" 2>/dev/null
    return 0
}

display_info_get() { # key
    [ -f "$DISPLAY_INFO" ] || return 0
    sed -n "s/^$1=//p" "$DISPLAY_INFO" 2>/dev/null | head -n 1
}

cmd_detect() {
    lg_ensure_dirs
    display_detect_modes
    ddi_sf=$(display_info_get sf); [ -n "$ddi_sf" ] || ddi_sf=off
    if flag_on display_oc; then ddi_state=on; else ddi_state=off; fi
    display_info_fill "$ddi_state" "$ddi_sf"
}

cmd_apply() {
    lg_ensure_dirs
    flag_on display_oc || return 0
    if ! display_supported; then
        lg_log warn display "settings 命令不可用，无法写入刷新率"
        return 1
    fi
    display_detect_modes
    da_stock=$(cat "$DISPLAY_STOCK" 2>/dev/null)
    case "$da_stock" in ''|*[!0-9]*) da_stock=0 ;; esac
    da_conf=$(conf_get display_hz auto)
    case "$da_conf" in auto|''|*[!0-9]*) da_hz=$da_stock ;; *) da_hz=$da_conf ;; esac
    if ! valid_hz "$da_hz"; then
        lg_log warn display "目标刷新率无效（${da_hz:-未检测到面板档位}）：请检测面板档位或手动填写 24–300 Hz"
        return 1
    fi

    # 首次接管前记录系统原值，restore 时写回
    if [ ! -f "$DISPLAY_ORIG" ]; then
        : > "$DISPLAY_ORIG.tmp" 2>/dev/null || return 1
        for da_k in peak_refresh_rate min_refresh_rate; do
            da_v=$(display_get "$da_k" 2>/dev/null)
            [ -n "$da_v" ] || da_v=null
            printf '%s\t%s\n' "$da_k" "$da_v" >> "$DISPLAY_ORIG.tmp"
        done
        mv -f "$DISPLAY_ORIG.tmp" "$DISPLAY_ORIG" 2>/dev/null || return 1
    fi

    da_rc=0
    if ! display_put peak_refresh_rate "$da_hz"; then
        lg_log warn display "写入 peak_refresh_rate=${da_hz} 失败或回读不符"
        da_rc=1
    fi
    if flag_on display_pin; then
        if ! display_put min_refresh_rate "$da_hz"; then
            lg_log warn display "写入 min_refresh_rate=${da_hz} 失败或回读不符"
        fi
    else
        # 取消锁定：把下限还原为首次接管前的原值
        da_omin=$(sed -n "s/^min_refresh_rate${TAB}//p" "$DISPLAY_ORIG" 2>/dev/null | head -n 1)
        if [ "$da_omin" = null ]; then
            settings delete system min_refresh_rate >/dev/null 2>&1 || :
        elif [ -n "$da_omin" ]; then
            settings put system min_refresh_rate "$da_omin" >/dev/null 2>&1 || :
        fi
    fi

    # 可选：SurfaceFlinger 1035 backdoor 配置索引（因机型而异，失败只记日志）
    da_sf=$(conf_get display_sf off)
    da_sf_state=off
    case "$da_sf" in
        off|'') ;;
        *)
            if command -v service >/dev/null 2>&1; then
                if service call SurfaceFlinger 1035 i32 "$da_sf" >/dev/null 2>&1; then
                    da_sf_state=ok
                else
                    da_sf_state=fail
                    lg_log warn display "SurfaceFlinger backdoor 索引 ${da_sf} 调用失败"
                fi
            else
                da_sf_state=unavailable
            fi ;;
    esac

    display_info_fill on "$da_sf_state"
    da_peak=$(display_info_get peak)
    da_min=$(display_info_get min)
    da_oc=$(display_info_get oc)
    if [ "$da_oc" = 1 ]; then
        lg_log info display "屏幕超频：目标 ${da_hz}Hz（面板声明最高 ${da_stock}Hz，+$((da_hz - da_stock))Hz）；peak=${da_peak} min=${da_min} SF=${da_sf_state}"
    else
        lg_log info display "屏幕刷新率：目标 ${da_hz}Hz（面板声明最高 ${da_stock:-未知}Hz）；peak=${da_peak} min=${da_min} SF=${da_sf_state}"
    fi
    return $da_rc
}

# 亮屏 / 开机后轻量检查：设置被系统改回才重新应用
cmd_ensure() {
    flag_on display_oc || return 0
    de_conf=$(conf_get display_hz auto)
    de_stock=$(cat "$DISPLAY_STOCK" 2>/dev/null)
    case "$de_stock" in ''|*[!0-9]*) de_stock=0 ;; esac
    case "$de_conf" in auto|''|*[!0-9]*) de_tgt=$de_stock ;; *) de_tgt=$de_conf ;; esac
    if display_supported && valid_hz "$de_tgt"; then
        de_peak=$(hz_num "$(display_get peak_refresh_rate 2>/dev/null)")
        if [ "$de_peak" = "$de_tgt" ]; then
            if flag_on display_pin; then
                de_min=$(hz_num "$(display_get min_refresh_rate 2>/dev/null)")
                [ "$de_min" = "$de_tgt" ] && return 0
            else
                return 0
            fi
        fi
    fi
    cmd_apply
}

cmd_restore() {
    lg_ensure_dirs
    if [ -f "$DISPLAY_ORIG" ] && display_supported; then
        while IFS="$TAB" read -r dr_k dr_v; do
            case "$dr_k" in peak_refresh_rate|min_refresh_rate) ;; *) continue ;; esac
            if [ "$dr_v" = null ]; then
                settings delete system "$dr_k" >/dev/null 2>&1 || :
            elif [ -n "$dr_v" ]; then
                settings put system "$dr_k" "$dr_v" >/dev/null 2>&1 || :
            fi
        done < "$DISPLAY_ORIG"
        rm -f "$DISPLAY_ORIG" 2>/dev/null
        lg_log info display "已恢复系统原始刷新率设置"
    fi
    display_detect_modes
    display_info_fill off off
}

cmd_info() {
    if [ ! -f "$DISPLAY_INFO" ]; then cmd_detect; fi
    printf 'modes\t%s\n' "$(cat "$DISPLAY_MODES" 2>/dev/null)"
    printf 'stock_max\t%s\n' "$(cat "$DISPLAY_STOCK" 2>/dev/null)"
    printf 'target\t%s\n' "$(display_info_get target)"
    printf 'peak\t%s\n' "$(display_info_get peak)"
    printf 'min\t%s\n' "$(display_info_get min)"
    printf 'sf\t%s\n' "$(display_info_get sf)"
    printf 'oc\t%s\n' "$(display_info_get oc)"
    printf 'state\t%s\n' "$(display_info_get state)"
}

lg_ensure_dirs
case "$1" in
    detect) cmd_detect ;;
    apply) cmd_apply ;;
    ensure) cmd_ensure ;;
    restore) cmd_restore ;;
    info|'') cmd_info ;;
    *) printf 'usage: %s detect|apply|ensure|restore|info\n' "$0" >&2; exit 1 ;;
esac
