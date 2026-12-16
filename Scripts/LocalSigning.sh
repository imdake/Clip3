#!/bin/bash
# 由 Makefile 在项目根目录调用。一次检查配置，另一次在 Xcode 构建结束后
# 为产物签名并验证。已安装的应用只用来比较身份，不安装、不启动、不改权限。
set -euo pipefail
export LC_ALL=C

fail() {
    printf 'Clip3 签名检查失败，%s\n' "$1" >&2
    exit 1
}

config=Config/LocalSigning.sha1
installed=/Applications/Clip3.app
signer=
if [[ -e "$config" || -L "$config" ]]; then
    # 将配置当作纯数据。拒绝空文件、多行、证书名称和“-”，防止误选同名身份
    # 或退回 ad-hoc。钥匙串里的私钥只由 codesign 访问，构建脚本不导出私钥。
    [[ -f "$config" && ! -L "$config" ]] || fail "$config 必须是普通文件。"
    signer=$(awk 'NR == 1 && length == 40 && !/[^0-9A-F]/ { id = $0 }
                  END { if (NR != 1 || !id) exit 1; print id }' "$config") ||
        fail "$config 必须只含一行 40 位大写十六进制证书指纹。"
elif [[ "$1" == required ]]; then
    fail "缺少 $config，不能使用临时签名代替固定身份。"
fi
if [[ $# == 1 ]]; then exit 0; fi

configuration=$2
app=$3
[[ ! "$app" -ef "$installed" ]] || fail "禁止原地重签已安装的 Clip3。"

# 指定要求（DR）由代码签名工具产生，描述下次升级时怎样辨认同一应用。
# 临时签名输出的行首可能带有“#”。要求为空时必须停止，不能把它当成无限制。
read_requirement() {
    local requirement
    requirement=$(codesign --display -r- "$@" 2>&1 | sed -nE 's/^#?[[:space:]]*designated => //p')
    [[ -n "$requirement" ]] || fail "无法读取应用的指定要求。"
    printf '%s\n' "$requirement"
}

if [[ -n "$signer" ]]; then
    # 本机自签证书不需要被设为系统信任根。直接按证书指纹选择签名身份，
    # 缺少证书、找不到对应私钥、用户取消访问时均中止。Debug 保留调试权限，
    # 但不能继承 Xcode 临时签名中随可执行文件变化的旧 DR。
    args=(--force --sign "$signer" --options runtime --timestamp=none)
    if [[ "$configuration" == Debug ]]; then args+=(--preserve-metadata=entitlements); fi
    codesign "${args[@]}" "$app" || fail "请检查配置的签名身份及其私钥是否可用。"

    # 先检查实际签名的叶证书，再检查应用自身声明的 DR。只有前者正确仍可能在
    # 升级后失去授权，例如签名者相同，但 DR 只接受上一版二进制文件的哈希。
    fingerprint=$(printf '%s' "$signer" | tr A-F a-f)
    expected="identifier \"cn.likexin.clip3\" and certificate leaf = H\"$fingerprint\""
    codesign --verify --strict --all-architectures -R "=$expected" "$app" ||
        fail "产物签名与指定的叶证书或 Bundle ID 不匹配。"
    architectures=$(lipo -archs "$app/Contents/MacOS/Clip3")
    for arch in $architectures; do
        actual=$(read_requirement --architecture "$arch" "$app")
        [[ "$actual" == "$expected" ]] || fail "$arch 的指定要求没有绑定配置的本机叶证书。"
    done
else
    # 无本机配置的源码检出与 CI 沿用 Xcode 的临时签名。仍须验证每个架构。
    codesign --verify --strict --all-architectures "$app"
fi

if [[ -e "$installed" ]]; then
    # 旧版 ad-hoc 的授权只适用于旧哈希。首次转到固定身份时提示重新授权；
    # 此后严格按 Apple TN3127 双向检查，避免更新丢失授权或无法回滚。
    info=$(codesign --display --verbose=2 "$installed" 2>&1) || fail "无法读取已安装的 Clip3 签名。"
    if grep -qx 'Signature=adhoc' <<< "$info"; then
        if [[ -n "$signer" ]]; then
            printf '%s\n' '首次从临时签名切换到固定身份，安装后可能需要为 Clip3 重新授权一次。' >&2
        fi
    else
        [[ -n "$signer" ]] || fail "已安装证书签名版，请先配置 $config，避免换回临时签名。"
        previous=$(read_requirement "$installed")
        current=$(read_requirement "$app")
        codesign --verify --strict --all-architectures -R "=$previous" "$app" &&
            codesign --verify --strict --all-architectures -R "=$current" "$installed" ||
            fail "新旧 Clip3 的签名身份不兼容，请保留已安装版本。"
    fi
fi
