#!/usr/bin/env bash

MODULE_TEMPLATE_DIR="module"
CWD=$(pwd)
TEMP_DIR="temp"
BIN_DIR="bin"
BUILD_DIR="build"
DL_SRCS=("direct" "archive" "apkmirror")

if [ "${GITHUB_TOKEN-}" ]; then GH_HEADER="Authorization: token ${GITHUB_TOKEN}"; else GH_HEADER=; fi
NEXT_VER_CODE=${NEXT_VER_CODE:-$(date +'%Y%m%d')}
OS=$(uname -o)

toml_prep() {
	if [ ! -f "$1" ]; then return 1; fi
	__TOML_FILE__=$1
	if [ "${1##*.}" == toml ]; then
		__TOML__=$($TOML --output json --file "$1" .)
	elif [ "${1##*.}" == json ]; then
		__TOML__=$(cat "$1")
	else abort "config extension not supported"; fi
}
toml_get_table_names() {
	if [ "${__TOML_FILE__##*.}" == toml ]; then
		sed -n 's/^\[\"\(.*\)\"\][[:space:]]*$/\1/p; s/^\[\([^].]*\)\][[:space:]]*$/\1/p' "$__TOML_FILE__"
	else
		jq -r -e '
			def app_group:
				if startswith("YouTube-Extended-") then 0
				elif startswith("YouTube-Music-Extended-") then 1
				else 2 end;
			def version_order:
				try (capture("(?<version>[0-9]+(\\.[0-9]+)+)$").version | split(".") | map(-(tonumber))) catch [0];
			[to_entries[] | select(.value | type == "object")]
			| sort_by([(.key | app_group), (.key | version_order), .key])
			| .[].key
		' <<<"$__TOML__"
	fi
}
toml_get_table_main() { jq -r -e 'to_entries | map(select(.value | type != "object")) | from_entries' <<<"$__TOML__"; }
toml_get_table() { jq -r -e ".\"${1}\"" <<<"$__TOML__"; }
toml_get() {
	local op quote_placeholder=$'\001'
	op=$(jq -r ".\"${2}\" | values" <<<"$1")
	if [ "$op" ]; then
		op="${op#"${op%%[![:space:]]*}"}"
		op="${op%"${op##*[![:space:]]}"}"
		op=${op//\\\'/$quote_placeholder}
		op=${op//"''"/$quote_placeholder}
		op=${op//"'"/'"'}
		op=${op//$quote_placeholder/$'\''}
		echo "$op"
	else return 1; fi
}

pr() { echo -e "\033[0;32m[+] ${1}\033[0m"; }
epr() {
	echo >&2 -e "\033[0;31m[-] ${1}\033[0m"
	if [ "${GITHUB_REPOSITORY-}" ]; then echo >&2 -e "::error::utils.sh [-] ${1}\n"; fi
}
wpr() {
	echo >&2 -e "\033[0;33m[!] ${1}\033[0m"
	if [ "${GITHUB_REPOSITORY-}" ]; then echo >&2 -e "::warning::utils.sh [!] ${1}\n"; fi
}

_clean_tmp() {
	rm -rf ./${TEMP_DIR}/*tmp.* ./${TEMP_DIR}/*tmp_* ./${TEMP_DIR}/*/*tmp.* ./${TEMP_DIR}/*-temporary-files ./*-temporary-files
}

abort() {
	if [ "${1-}" != --silent ]; then epr "ABORT: ${1-}"; fi
	_clean_tmp
	trap - SIGTERM SIGINT EXIT
	kill -9 -- -$$ 2>/dev/null
	exit 1
}
java() {
	if [ "${JAVA_HOME_21_X64-}" ]; then
		env -i JAVA_HOME="$JAVA_HOME_21_X64" "$JAVA_HOME_21_X64"/bin/java --enable-native-access=ALL-UNNAMED "$@"
	else
		env -i java --enable-native-access=ALL-UNNAMED "$@"
	fi
}

get_reseam_prebuilts() {
	local cli_src=$1 cli_ver=$2 patches_src=$3 patches_ver=$4 configured_index_url=${5-}
	local cli_release_url="https://api.github.com/repos/${cli_src}/releases"
	local patches_release_url="https://api.github.com/repos/${patches_src}/releases"
	local cli_release patches_release cli_tag patches_tag cli_asset patches_asset patches_index_url
	local cli_dir="${TEMP_DIR}/reseam-cli-${cli_src//\//-}"
	local patches_dir="${TEMP_DIR}/reseam-patches-${patches_src//\//-}"

	if [ "$OS" != "GNU/Linux" ] || [ "$(uname -m)" != "x86_64" ]; then
		epr "Reseam builds currently require Linux x86_64 and Java 17 or newer."
		return 1
	fi
	mkdir -p "$cli_dir" "$patches_dir"
	local cli_release_path=latest patches_release_path=latest
	if [ "$cli_ver" = "dev" ]; then
		cli_release=$(gh_req "$cli_release_url" - | jq -e '.[0]') || return 1
	else
		[ "$cli_ver" = latest ] || cli_release_path="tags/v${cli_ver#v}"
		cli_release=$(gh_req "${cli_release_url}/${cli_release_path}" -) || return 1
	fi
	if [ "$patches_ver" = "dev" ]; then
		patches_release=$(gh_req "$patches_release_url" - | jq -e '.[0]') || return 1
	else
		[ "$patches_ver" = latest ] || patches_release_path="tags/v${patches_ver#v}"
		patches_release=$(gh_req "${patches_release_url}/${patches_release_path}" -) || return 1
	fi

	cli_tag=$(jq -e -r '.tag_name | strings | ltrimstr("v")' <<<"$cli_release") || return 1
	patches_tag=$(jq -e -r '.tag_name | strings | ltrimstr("v")' <<<"$patches_release") || return 1
	cli_asset=$(jq -e -r '[.assets[] | select(.name == "reseam-linux-x64")] | if length == 1 then .[0].browser_download_url else error("Expected one reseam-linux-x64 release asset") end' <<<"$cli_release") || return 1
	patches_asset=$(jq -e -r '[.assets[] | select(.name | endswith(".reseam"))] | if length == 1 then .[0].browser_download_url else error("Expected one .reseam release asset") end' <<<"$patches_release") || return 1
	if [ -n "$configured_index_url" ]; then
		patches_index_url=$configured_index_url
	else
		patches_index_url=$(jq -r '[.assets[] | select(.name == "patches.json")] | if length == 1 then .[0].browser_download_url else empty end' <<<"$patches_release") || return 1
		if [ -z "$patches_index_url" ]; then
			if [ "$patches_src" = "Reseam/patches" ]; then
				patches_index_url="https://api.reseam.app/patches.json"
			else
				epr "The Reseam patches release must include patches.json or configure reseam-index-url."
				return 1
			fi
		fi
	fi
	[[ "$patches_index_url" == https://* ]] || {
		epr "reseam-index-url must use HTTPS."
		return 1
	}

	local cli_file="${cli_dir}/reseam-${cli_tag}-linux-x64"
	local patches_file="${patches_dir}/${patches_src##*/}-${patches_tag}.reseam"
	gh_dl "$cli_file" "$cli_asset" >&2 && chmod +x "$cli_file" && gh_dl "$patches_file" "$patches_asset" >&2 || return 1
	printf '%s %s %s %s %s\n' "$cli_file" "$cli_tag" "$patches_file" "$patches_tag" "$patches_index_url"
}

set_prebuilts() {
	APKSIGNER="${BIN_DIR}/apksigner.jar"
	local arch
	arch=$(uname -m)
	if [ "$arch" = aarch64 ]; then arch=arm64; elif [ "${arch:0:5}" = "armv7" ]; then arch=arm; fi
	HTMLQ="${BIN_DIR}/htmlq/htmlq-${arch}"
	TOML="${BIN_DIR}/toml/tq-${arch}"
}

reseam_supported_version() {
	local patches_src=$1 tag=$2 pkg_name=$3 source_file source ref
	case "$pkg_name" in
		com.google.android.youtube)
			source_file=apps/youtube/patch/src/main/kotlin/app/reseam/patches/youtube/core/YouTube.kt
			;;
		com.google.android.apps.youtube.music)
			source_file=apps/youtube-music/patch/src/main/kotlin/app/reseam/patches/youtubemusic/core/YouTubeMusic.kt
			;;
		*) return 2 ;;
	esac

	local refs=("$tag")
	[[ "$tag" == v* ]] || refs+=("v$tag")
	for ref in "${refs[@]}"; do
		if source=$(req "https://raw.githubusercontent.com/${patches_src}/${ref}/${source_file}" - 2>/dev/null); then
			break
		fi
		source=""
	done
	if [ -n "$source" ]; then
		grep -E 'CompatiblePackage[[:space:]]*=' <<<"$source" |
			grep -oE '"[0-9]+(\.[0-9]+){2,3}"' |
			tr -d '"' | sort -V | tail -1
		return
	fi

	local release index_url index
	release=$(gh_req "https://api.github.com/repos/${patches_src}/releases/tags/v${tag#v}" -) || return 1
	index_url=$(jq -e -r '[.assets[] | select(.name == "patches.json")] | if length == 1 then .[0].browser_download_url else empty end' <<<"$release") || return 1
	[ -n "$index_url" ] || return 1
	index=$(req "$index_url" -) || return 1
	jq -r --arg tag "${tag#v}" --arg pkg "$pkg_name" '
		.releases[]
		| select((.version | ltrimstr("v")) == $tag)
		| .patches[]?
		| .compatibility.packages[]?
		| select(.package == $pkg)
		| .versions[]?
		| select(test("^[0-9]+(\\.[0-9]+){2,3}$"))
	' <<<"$index" | sort -V | tail -1
}

config_update() {
	if [ -f build-meta.json ] && ! jq -e '(.patches | type == "object") and (.cli | type == "object")' build-meta.json >/dev/null; then
		abort "config_update error: invalid build-meta.json"
	fi
	declare -A sources release_tags reseam_versions
	: >"$TEMP_DIR"/skipped
	local selected_json='[]' version_updates='{}'
	local prcfg=false
	for table_name in $(toml_get_table_names); do
		if [ -z "$table_name" ]; then continue; fi
		t=$(toml_get_table "$table_name")
		enabled=$(toml_get "$t" enabled) || enabled=true
		if [ "$enabled" = "false" ]; then continue; fi
		PATCHER=$(toml_get "$t" patcher) || PATCHER=reseam
		[ "$PATCHER" = reseam ] || abort "config_update error: only the Reseam patcher is supported"
		PATCHES_SRC=$(toml_get "$t" patches-source) || PATCHES_SRC=$DEF_PATCHES_SRC
		PATCHES_VER=$(toml_get "$t" patches-version) || PATCHES_VER=$DEF_PATCHES_VER
		local source_key="$PATCHES_SRC/$PATCHES_VER" tag_name="" release_tag=""
		if [[ -v sources["$source_key"] ]]; then
			if [ "${sources["$source_key"]}" = 1 ]; then
				selected_json=$(jq --arg table "$table_name" '. + [$table] | unique' <<<"$selected_json")
			fi
			release_tag=${release_tags["$source_key"]-}
			tag_name=$release_tag
		else
			sources["$source_key"]=0
			local metadata_key="${PATCHES_SRC}@${PATCHES_VER}"
			local previous_version=""
			if [ -f build-meta.json ]; then
				previous_version=$(jq -r --arg key "$metadata_key" '.patches[$key].version // empty' build-meta.json)
			fi
			local rv_rel="https://api.github.com/repos/${PATCHES_SRC}/releases"
			if [ "$PATCHES_VER" = "dev" ]; then
				last_patches=$(gh_req "$rv_rel" - | jq -e -r '.[0]') || continue
			elif [ "$PATCHES_VER" = "latest" ]; then
				last_patches=$(gh_req "$rv_rel/latest" -) || continue
			else
				last_patches=$(gh_req "$rv_rel/tags/${PATCHES_VER}" -) || continue
			fi
			tag_name=$(jq -e -r '.tag_name' <<<"$last_patches") || abort "config_update error: No tag name"
			release_tag=$tag_name
			release_tags["$source_key"]=$release_tag
			last_patches=$(jq -e -r '[.assets[] | select(.name | endswith(".reseam")) | .name] | if length == 1 then .[0] else empty end' <<<"$last_patches") || continue
			if [ "$last_patches" ]; then
				tag_name=${tag_name#v}
				if [ "$previous_version" != "$tag_name" ]; then
					sources["$source_key"]=1
					prcfg=true
					selected_json=$(jq --arg table "$table_name" '. + [$table] | unique' <<<"$selected_json")
				fi
			fi
		fi
		if [ "${sources["$source_key"]}" = 1 ] && [ "$(toml_get "$t" version || :)" = auto ]; then
			local pkg_name current_version supported_version version_key
			pkg_name=$(toml_get "$t" pkg-name) || pkg_name=""
			if [[ "$pkg_name" = com.google.android.youtube || "$pkg_name" = com.google.android.apps.youtube.music ]]; then
				version_key="${PATCHES_SRC}@${release_tag}:${pkg_name}"
				if [[ -v reseam_versions["$version_key"] ]]; then
					supported_version=${reseam_versions["$version_key"]}
				else
					supported_version=$(reseam_supported_version "$PATCHES_SRC" "$release_tag" "$pkg_name") ||
						abort "config_update error: could not read Reseam supported app versions"
					[ -n "$supported_version" ] ||
						abort "config_update error: no supported version found for '$pkg_name' in '$tag_name'"
					reseam_versions["$version_key"]=$supported_version
				fi
				current_version=$(toml_get "$t" version) || current_version=""
				if [ "$current_version" != "$supported_version" ]; then
					version_updates=$(jq --arg table "$table_name" --arg version "$supported_version" \
						'. + {($table): $version}' <<<"$version_updates")
					selected_json=$(jq --arg table "$table_name" '. + [$table] | unique' <<<"$selected_json")
					prcfg=true
				fi
			fi
		fi
	done
	if [ "$prcfg" = true ]; then
		jq --argjson selected "$selected_json" --argjson versions "$version_updates" '
			to_entries
			| map(select((.key as $key | $selected | index($key)) != null or (.value | type != "object")))
			| map(if $versions[.key] then .value.version = $versions[.key] else . end)
			| from_entries' <<<"$__TOML__"
	fi
}

_req() {
	local ip="$1" op="$2"
	shift 2
	local dlp="$op"
	if [ "$op" != - ]; then
		if [ -f "$op" ]; then return; fi
		dlp="$(dirname "$op")/tmp.$(basename "$op")"
		if [ -f "$dlp" ]; then
			while [ -f "$dlp" ]; do sleep 1; done
			return
		fi
	fi
	if ! curl -L -c "$TEMP_DIR/cookie.txt" -b "$TEMP_DIR/cookie.txt" --connect-timeout 10 --retry 3 --retry-delay 5 --retry-max-time 30 --fail -s -S "$@" "$ip" -o "$dlp"; then
		epr "Request failed: $ip"
		if [ "$dlp" != - ]; then rm -f "$dlp"; fi
		return 1
	fi
	if [ "$dlp" != - ]; then
		mv -f "$dlp" "$op"
	fi
}
req() { _req "$1" "$2" -H "User-Agent: Mozilla/5.0 (X11; Linux x86_64; rv:108.0) Gecko/20100101 Firefox/108.0"; }
gh_req() { _req "$1" "$2" -H "$GH_HEADER"; }
gh_dl() {
	if [ ! -f "$1" ]; then
		pr "Getting '$1' from '$2'"
		_req "$2" "$1" -H "$GH_HEADER" -H "Accept: application/octet-stream"
	fi
}

log() { echo -e "$1  " >>"build.md"; }
previous_patches_ver() {
	[ -f build-meta.json ] || return 1
	jq -e -r --arg key "$1@$2" '.patches[$key].version // empty' build-meta.json
}
previous_build_patches_ver() {
	local profile=$1 line previous_profile version
	profile=${profile% \(arm64-v8a\)}
	profile=${profile% \(arm-v7a\)}
	profile=${profile% \(x86_64\)}
	profile=${profile% \(x86\)}
	[ -n "${PREVIOUS_BUILD_LOG-}" ] && [ -f "$PREVIOUS_BUILD_LOG" ] || return 1
	while IFS= read -r line; do
		previous_profile=${line%%,*}
		previous_profile=${previous_profile% \(arm64-v8a\)}
		previous_profile=${previous_profile% \(arm-v7a\)}
		previous_profile=${previous_profile% \(x86_64\)}
		previous_profile=${previous_profile% \(x86\)}
		[ "$previous_profile" = "$profile" ] || continue
		version=${line#*, }
		[ "$version" != "$line" ] && [ "$version" != unknown ] || continue
		printf '%s\n' "$version"
		return 0
	done <"$PREVIOUS_BUILD_LOG"
	return 1
}
log_failed_build() {
	local table=$1 patches_src=$2 configured_patches_ver=$3 patches_ver
	printf '%s@%s\n' "$patches_src" "$configured_patches_ver" >>"${TEMP_DIR}/failed-patch-sources"
	if ! patches_ver=$(previous_build_patches_ver "$table"); then
		if ! patches_ver=$(previous_patches_ver "$patches_src" "$configured_patches_ver"); then
			patches_ver=unknown
		fi
	fi
	log "${table}, ${patches_ver}"
}
format_build_log() {
	local tmp
	tmp=$(mktemp -p "$TEMP_DIR")
	awk '
		function group(line) {
			if (line ~ /^YouTube-Music-Extended-/) return "rvx-music"
			if (line ~ /^YouTube-Extended-/) return "rvx-youtube"
			if (line ~ /^YouTube(-Music)?-Reseam,/) return "reseam"
			return ""
		}
		function emit(line, current_group) {
			current_group = group(line)
			if (current_group != "") {
				if (previous_group != "" && current_group != previous_group) print ""
				previous_group = current_group
			}
			print line
		}
		{
			line = $0
			sub(/[[:space:]]+$/, "", line)
			if (line ~ /^YouTube-(Music-)?Extended.*: [0-9]/) sub(/: [0-9][0-9.]*$/, "", line)
			# Collapse the arm64-v8a/arm-v7a pair of the same build into one line.
			if (pending != "") {
				pending_key = pending
				sub(/ \(arm64-v8a\)/, "", pending_key)
				line_key = line
				sub(/ \(arm-v7a\)/, "", line_key)
				if (line ~ /^YouTube.* \(arm-v7a\), / && pending_key == line_key) {
					sub(/ \(arm64-v8a\), /, ", ", pending)
					emit(pending)
					pending = ""
					next
				}
				emit(pending)
				pending = ""
			}
			if (line ~ /^YouTube.* \(arm64-v8a\), /) {
				pending = line
				next
			}
			emit(line)
		}
		END { if (pending != "") emit(pending) }
	' build.md >"$tmp"
	mv -f "$tmp" build.md
}
merge_build_log() {
	local previous_log=${PREVIOUS_BUILD_LOG:-"${TEMP_DIR}/previous-build.md"}
	[ -f "$previous_log" ] || : >"$previous_log"
	local tmp
	tmp=$(mktemp -p "$TEMP_DIR")
	awk -v previous="$previous_log" -v current="build.md" '
		function trim(line) {
			sub(/^[[:space:]]+/, "", line)
			sub(/[[:space:]]+$/, "", line)
			return line
		}
		function profile_rank(profile) {
			if (profile ~ /^YouTube-Extended-/) return 0
			if (profile ~ /^YouTube-Music-Extended-/) return 1
			if (profile ~ /^YouTube(-Music)?-Reseam,?/) return 2
			return 3
		}
		function profile_version(profile) {
			if (profile ~ /^YouTube-Music-Extended-/) sub(/^YouTube-Music-Extended-/, "", profile)
			else if (profile ~ /^YouTube-Extended-/) sub(/^YouTube-Extended-/, "", profile)
			sub(/[[:space:]]+\(.*/, "", profile)
			if (profile ~ /^[0-9]+(\.[0-9]+)+$/) return profile
			return ""
		}
		function version_compare(a, b, a_count, b_count, a_parts, b_parts, i, max_count, av, bv) {
			a_count = split(a, a_parts, ".")
			b_count = split(b, b_parts, ".")
			max_count = a_count > b_count ? a_count : b_count
			for (i = 1; i <= max_count; i++) {
				av = i <= a_count ? a_parts[i] + 0 : 0
				bv = i <= b_count ? b_parts[i] + 0 : 0
				if (av != bv) return av > bv ? 1 : -1
			}
			return 0
		}
		function profile_before(a, b, rank_a, rank_b, version_a, version_b, comparison) {
			rank_a = profile_rank(a)
			rank_b = profile_rank(b)
			if (rank_a != rank_b) return rank_a < rank_b
			if (rank_a <= 1) {
				version_a = profile_version(a)
				version_b = profile_version(b)
				if (version_a != "" && version_b != "") {
					comparison = version_compare(version_a, version_b)
					if (comparison != 0) return comparison > 0
				}
			} else if (rank_a == 2 && a != b) {
				return a < b
			}
			return 0
		}
		function set_footer(line) {
			if (line ~ /^Install \[/ && line ~ /Reseam\/gmscore/) {
				footer["reseam-microg"] = line
			} else if (line ~ /^Install \[zygisk-detach\]/) {
				footer["zygisk-detach"] = line
			} else if (line ~ /^Patches: \[RVX\]/) {
				footer["rvx-patches"] = line
			} else if (line ~ /^Patches: \[Reseam\]/) {
				footer["reseam-patches"] = line
			} else if (line ~ /^CLI: \[Reseam\]/) {
				footer["reseam-cli"] = line
			} else if (line ~ /^\[revanced-extended-module\]/) {
				footer["module-repository"] = line
			}
		}
		{
			line = trim($0)
			if (line == "") next
			if (line ~ /^YouTube[^,]*,[[:space:]]+/) {
				profile = line
				sub(/,.*/, "", profile)
				if (!(profile in profiles)) profile_order[++profile_count] = profile
				if (FILENAME == current && profile in profiles &&
					line ~ /,[[:space:]]unknown$/ &&
					profiles[profile] !~ /,[[:space:]]unknown$/) next
				profiles[profile] = line
			} else if (line ~ /^(Install \[|Patches: \[|CLI: \[|\[revanced-extended-module\])/)
				set_footer(line)
			else if (FILENAME == current)
				misc[++misc_count] = line
		}
		END {
			for (i = 2; i <= profile_count; i++) {
				profile = profile_order[i]
				j = i - 1
				while (j >= 1 && profile_before(profile, profile_order[j])) {
					profile_order[j + 1] = profile_order[j]
					j--
				}
				profile_order[j + 1] = profile
			}

			for (i = 1; i <= profile_count; i++) {
				profile = profile_order[i]
				line = profiles[profile]
				if (profile ~ /^YouTube-Music-Extended-/) group = "rvx-music"
				else if (profile ~ /^YouTube-Extended-/) group = "rvx-youtube"
				else if (profile ~ /^YouTube(-Music)?-Reseam,?/) group = "reseam"
				else group = "other"
				if (i > 1 && group != previous_group) print ""
				print line
				previous_group = group
				printed_profiles = 1
			}

			order[1] = "reseam-microg"
			order[2] = "zygisk-detach"
			order[3] = "rvx-patches"
			order[4] = "reseam-patches"
			order[5] = "reseam-cli"
			order[6] = "module-repository"
			for (i = 1; i <= 6; i++) {
				if (!(order[i] in footer)) continue
				if (i <= 2) current_footer_section = "install"
				else if (i <= 5) current_footer_section = "references"
				else current_footer_section = "module"
				if (printed_footer && previous_footer_section != current_footer_section) print ""
				if (!printed_footer && printed_profiles) print ""
				print footer[order[i]]
				previous_footer_section = current_footer_section
				printed_footer = 1
			}

			for (i = 1; i <= misc_count; i++) {
				if (i == 1 && (printed_profiles || printed_footer)) print ""
				print misc[i]
			}
		}
	' "$previous_log" build.md >"$tmp"
	mv -f "$tmp" build.md
}
changelog_log_once() {
	local file=$1 entry=$2
	touch "$file"
	grep -Fxq "$entry" "$file" || echo "$entry" >>"$file"
}
get_highest_ver() {
	local vers m
	vers=$(tee)
	m=$(head -1 <<<"$vers")
	if ! semver_validate "$m"; then echo "$m"; else sort -s -t- -k1,1Vr <<<"$vers" | head -1; fi
}
semver_validate() {
	local a="${1%-*}"
	local a="${a#v}"
	local ac="${a//[.0-9]/}"
	[ ${#ac} = 0 ]
}
isoneof() {
	local i=$1 v
	shift
	for v; do [ "$v" = "$i" ] && return 0; done
	return 1
}

merge_splits() {
	local bundle=$1 output=$2
	pr "Merging splits"
	if [ ! -f "$TEMP_DIR/apkeditor.jar" ]; then
		local resp dlurl
		resp=$(gh_req "https://api.github.com/repos/REAndroid/APKEditor/releases/latest" -) || return 1
		dlurl=$(jq -e -r '.assets[] | select(.name | endswith(".jar")) | .browser_download_url' <<<"$resp") || return 1
		gh_dl "$TEMP_DIR/apkeditor.jar" "$dlurl" >/dev/null || return 1
	fi
	if ! OP=$(java -jar "$TEMP_DIR/apkeditor.jar" merge -i "$bundle" -o "${output}-unsigned" -clean-meta -f 2>&1); then
		epr "APKEditor error: $OP"
		return 1
	fi
	# sign the merged stock apk
	if ! OP=$(java -jar "$APKSIGNER" sign --ks "${CWD}/keys/rvx/ks-p12.keystore" --ks-pass pass:123456789 --key-pass pass:123456789 --ks-key-alias jhc \
		--out "${output}" "${output}-unsigned"); then
		epr "apksigner error: $OP"
		return 1
	fi
	rm "${output}.idsig" "${output}-unsigned" 2>/dev/null || :
	return 0
}

# -------------------- apkmirror --------------------
apkmirror_search() {
	local resp="$1" dpi="$2" arch="$3" apk_bundle="$4"
	local dlurl="" node app_table emptyCheck

	local apparch=('universal' 'noarch' 'arm64-v8a + armeabi-v7a')
	if [ "$arch" != "all" ]; then
		apparch+=("$arch")
	fi

	local appdpi=("nodpi" "anydpi")
	if [ "$dpi" ]; then
		appdpi+=($dpi)
	fi

	for ((n = 1; n < 40; n++)); do
		node=$($HTMLQ "div.table-row.headerFont:nth-last-child($n)" -r "span:nth-child(n+3)" <<<"$resp")
		if [ -z "$node" ]; then break; fi
		emptyCheck=$($HTMLQ -t -w "div.table-cell:nth-child(1) > a:nth-child(1)" <<<"$node" | xargs)
		if [ -z "$emptyCheck" ]; then break; fi
		app_table=$($HTMLQ --text --ignore-whitespace <<<"$node")
		if [ "$(sed -n 3p <<<"$app_table")" != "$apk_bundle" ]; then continue; fi
		dlurl=$($HTMLQ --base https://www.apkmirror.com --attribute href "div:nth-child(1) > a:nth-child(1)" <<<"$node")
		if isoneof "$(sed -n 6p <<<"$app_table")" "${appdpi[@]}" &&
			isoneof "$(sed -n 4p <<<"$app_table")" "${apparch[@]}"; then
			echo "$dlurl"
			return 0
		fi
	done
	if [ "$n" -eq 2 ] && [ "$dlurl" ]; then
		# only one apk exists, return it
		echo "$dlurl"
		return 0
	fi
	return 1
}
dl_apkmirror() {
	local url=$1 version=${2// /-} output=$3 arch=$4 dpi=$5 is_bundle=false

	if [ -f "${output}.apkm" ]; then
		merge_splits "${output}.apkm" "${output}"
		return 0
	fi

	if [ "$arch" = "arm-v7a" ]; then arch="armeabi-v7a"; fi
	local resp node app_table apkmname dlurl=""
	apkmname=$($HTMLQ "h1.marginZero" --text <<<"$__APKMIRROR_RESP__")
	apkmname="${apkmname,,}" apkmname="${apkmname// /-}" apkmname="${apkmname//[^a-z0-9-]/}"
	url="${url}/${apkmname}-${version//./-}-release/"
	resp=$(req "$url" -) || return 1
	node=$($HTMLQ "div.table-row.headerFont:nth-last-child(1)" -r "span:nth-child(n+3)" <<<"$resp")
	if [ "$node" ]; then
		for type in APK BUNDLE; do
			if dlurl=$(apkmirror_search "$resp" "$dpi" "$arch" "$type"); then
				if [ "$type" = "BUNDLE" ]; then
					is_bundle=true
				else is_bundle=false; fi
				break 2
			fi
		done
		if [ -z "$dlurl" ]; then return 1; fi
		resp=$(req "$dlurl" -)
	fi
	url=$(echo "$resp" | $HTMLQ --base https://www.apkmirror.com --attribute href "a.btn") || return 1
	url=$(req "$url" - | $HTMLQ --base https://www.apkmirror.com --attribute href "span > a[rel = nofollow]") || return 1

	if [ "$is_bundle" = true ]; then
		req "$url" "${output}.apkm" || return 1
		merge_splits "${output}.apkm" "${output}"
	else
		req "$url" "${output}" || return 1
	fi
}
get_apkmirror_vers() {
	local vers apkm_resp
	apkm_resp=$(req "https://www.apkmirror.com/uploads/?appcategory=${__APKMIRROR_CAT__}" -)
	vers=$(sed -n 's;.*Version:</span><span class="infoSlide-value">\(.*\) </span>.*;\1;p' <<<"$apkm_resp" | awk '{$1=$1}1')

	vers=$(grep -iv "\(beta\|alpha\)" <<<"$vers")
	local v r_vers=()
	local IFS=$'\n'
	for v in $vers; do
		grep -iq "${v} \(beta\|alpha\)" <<<"$apkm_resp" || r_vers+=("$v")
	done
	echo "${r_vers[*]}"
}
get_apkmirror_pkg_name() { sed -n 's;.*id=\(.*\)" class="accent_color.*;\1;p' <<<"$__APKMIRROR_RESP__"; }
get_apkmirror_resp() {
	__APKMIRROR_RESP__=$(req "${1}" -) || return 1
	__APKMIRROR_CAT__="${1##*/}"
}

# -------------------- uptodown --------------------
get_uptodown_resp() {
	__UPTODOWN_RESP__=$(req "${1}/versions" -) || return 1
	__UPTODOWN_RESP_PKG__=$(req "${1}/download" -) || return 1
}
get_uptodown_vers() { $HTMLQ --text ".version" <<<"$__UPTODOWN_RESP__"; }
dl_uptodown() {
	local uptodown_dlurl=$1 version=$2 output=$3 arch=$4 _dpi=$5
	if [ "$arch" = "arm-v7a" ]; then arch="armeabi-v7a"; fi

	local apparch=('arm64-v8a, armeabi-v7a, x86_64' 'arm64-v8a, armeabi-v7a, x86, x86_64' 'arm64-v8a, armeabi-v7a')
	if [ "$arch" != "all" ]; then
		apparch+=("$arch")
	fi

	local op resp data_code
	data_code=$($HTMLQ "#detail-app-name" --attribute data-code <<<"$__UPTODOWN_RESP__")
	local versionURL=""
	local is_bundle=false
	for i in {1..20}; do
		resp=$(req "${uptodown_dlurl}/apps/${data_code}/versions/${i}" -)
		if ! op=$(jq -e -r ".data | map(select(.version == \"${version}\")) | .[0]" <<<"$resp"); then
			continue
		fi
		if [ "$(jq -e -r ".kindFile" <<<"$op")" = "xapk" ]; then is_bundle=true; fi
		if versionURL=$(jq -e -r '.versionURL' <<<"$op"); then break; else return 1; fi
	done
	if [ -z "$versionURL" ]; then return 1; fi
	versionURL=$(jq -e -r '.url + "/" + .extraURL + "/" + (.versionID | tostring)' <<<"$versionURL")
	resp=$(req "$versionURL" -) || return 1

	local data_version files node_arch="" data_file_id node_class
	data_version=$($HTMLQ '.button.variants' --attribute data-version <<<"$resp") || return 1
	if [ "$data_version" ]; then
		files=$(req "${uptodown_dlurl%/*}/app/${data_code}/version/${data_version}/files" - | jq -e -r .content) || return 1
		for ((n = 1; n < 12; n += 1)); do
			node_class=$($HTMLQ -w -t ".content > :nth-child($n)" --attribute class <<<"$files") || return 1
			if [ "$node_class" != "variant" ]; then
				node_arch=$($HTMLQ -w -t ".content > :nth-child($n)" <<<"$files" | xargs) || return 1
				continue
			fi
			if [ -z "$node_arch" ]; then return 1; fi
			if ! isoneof "$node_arch" "${apparch[@]}"; then continue; fi

			file_type=$($HTMLQ -w -t ".content > :nth-child($n) > .v-file > span" <<<"$files") || return 1
			if [ "$file_type" = "xapk" ]; then is_bundle=true; else is_bundle=false; fi
			data_file_id=$($HTMLQ ".content > :nth-child($n) > .v-report" --attribute data-file-id <<<"$files") || return 1
			resp=$(req "${uptodown_dlurl}/download/${data_file_id}-x" -)
			break
		done
		if [ $n -eq 12 ]; then return 1; fi
	fi
	local data_url
	data_url=$($HTMLQ "#detail-download-button" --attribute data-url <<<"$resp") || return 1
	if [ $is_bundle = true ]; then
		req "https://dw.uptodown.com/dwn/${data_url}" "$output.apkm" || return 1
		merge_splits "${output}.apkm" "${output}"
	else
		req "https://dw.uptodown.com/dwn/${data_url}" "$output"
	fi
}
get_uptodown_pkg_name() { $HTMLQ --text "tr.full:nth-child(1) > td:nth-child(3)" <<<"$__UPTODOWN_RESP_PKG__"; }

# -------------------- archive --------------------
dl_archive() {
	local url=$1 version=$2 output=$3 arch=$4
	local path version=${version// /}

	if [ -f "${output}.apkm" ]; then
		merge_splits "${output}.apkm" "$output"
		return 0
	fi

	if ! path=$(grep -m1 "${version_f#v}-${arch// /}" <<<"$__ARCHIVE_RESP__"); then
		path=$(grep -m1 "${version_f#v}-all" <<<"$__ARCHIVE_RESP__") || return 1
	fi

	if [ "${path##*.}" = "apkm" ]; then
		req "${url}/${path}" "${output}.apkm" || return 1
		merge_splits "${output}.apkm" "$output"
	else
		req "${url}/${path}" "${output}" || return 1
	fi
}
get_archive_resp() {
        local r
        r=$(req "$1" -)
        if [ -z "$r" ]; then
                return 1
        fi

        __ARCHIVE_RESP__=$(sed -n 's/.*href="\([^"]*\.apk\)".*/\1/p' <<<"$r")

        local first_apk
        first_apk=$(printf '%s\n' "$__ARCHIVE_RESP__" | grep -m1 '\.apk$' | awk -F/ '{print $NF}' || true)
        if [ -n "$first_apk" ]; then
                first_apk=${first_apk%.apk}
                first_apk=${first_apk%-all}
                first_apk=${first_apk%-arm64-v8a}
                first_apk=${first_apk%-arm-v7a}
                first_apk=${first_apk%-x86_64}
                first_apk=${first_apk%-x86}
                if [[ "$first_apk" =~ -v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
                        first_apk=${first_apk%-*}
                fi
                __ARCHIVE_PKG_NAME__="$first_apk"
        else
                __ARCHIVE_PKG_NAME__=$(awk -F/ '{print $NF}' <<<"$1")
        fi
}
get_archive_vers() { sed 's/^[^-]*-//;s/-\(all\|arm64-v8a\|arm-v7a\)\.\(apk\|apkm\)//g' <<<"$__ARCHIVE_RESP__"; }
get_archive_pkg_name() { echo "$__ARCHIVE_PKG_NAME__"; }

# -------------------- direct --------------------
dl_direct() {
	local url=$1 version=${2// /-} output=$3 arch=$4 _dpi=$5
	if ! grep -q "${version_f#v}-${arch// /}" <<<"$url"; then
		epr "Given direct-dlurl for $output is not compatible. Set proper 'arch' and 'version' options."
		return 1
	fi
	if [ "${url##*.}" = "apkm" ]; then
		req "$url" "${output}.apkm" || return 1
		merge_splits "${output}.apkm" "$output"
	else
		req "$url" "${output}" || return 1
	fi
}
get_direct_vers() { cut -d- -f2 <<<"$__DIRECT_APKNAME__"; }
get_direct_pkg_name() { cut -d- -f1 <<<"$__DIRECT_APKNAME__"; }
get_direct_resp() { __DIRECT_APKNAME__=$(awk -F/ '{print $NF}' <<<"$1"); }
# --------------------------------------------------

patch_apk() {
	local stock_input=$1 patched_apk=$2 patcher_args=$3 cli_jar=$4 patches_jar=$5
	[ "${6:-}" = reseam ] || { epr "Only the Reseam patcher is supported."; return 1; }
	if [ "${6:-}" = reseam ]; then
		local trust_key signing_dir="${RESEAM_SIGNING_DIR:-${CWD}/keys/reseam}"
		local signing_key="${signing_dir}/signing.pk8" signing_cert="${signing_dir}/signing.der"
		if [ "${RESEAM_TRUST_URL-}" = "${7-}" ] && [ -n "${RESEAM_TRUST_KEY-}" ]; then
			trust_key=$RESEAM_TRUST_KEY
		else
			pr "Fetching Reseam trust key"
			trust_key=$(_req "${7-}" - -H "User-Agent: Mozilla/5.0 (X11; Linux x86_64; rv:108.0) Gecko/20100101 Firefox/108.0" \
				--connect-timeout 30 --max-time 180 --retry 5 --retry-delay 5 --retry-max-time 180 |
				jq -er '.bundle.public_key | strings | select(test("^[[:xdigit:]]{64}$"))') || return 1
			RESEAM_TRUST_URL=${7-}
			RESEAM_TRUST_KEY=$trust_key
		fi
		[[ ! -e "$signing_key" && ! -e "$signing_cert" || -f "$signing_key" && -f "$signing_cert" ]] || return 1
		install -d -m 700 "$signing_dir" || return 1
		pr "Patching with Reseam"
		RUST_LOG=info "$cli_jar" patch "$stock_input" --bundle "$patches_jar" --trust "$trust_key" --output "$patched_apk" --key "$signing_key" --cert "$signing_cert" "${@:8}" || { rm -f "$patched_apk"; return 1; }
		[[ -f "$patched_apk" && -f "$signing_key" && -f "$signing_cert" ]] || return 1
		chmod 600 "$signing_key" "$signing_cert" || return 1
		return 0
	fi

	local tmp_files
	tmp_files="$(pwd)/$(mktemp -d -p "$TEMP_DIR")"

	local purge_flag=""
	if java -jar "$cli_jar" patch --help 2>&1 | grep -qE '(^|[^[:alnum:]_-])--purge($|[^[:alnum:]_-])'; then
		purge_flag="--purge"
	fi

	local cmd="java -jar '$cli_jar' patch '$stock_input' $purge_flag -o '$patched_apk' -p '$patches_jar' --keystore='${CWD}/keys/rvx/ks.keystore' \
--keystore-entry-password=123456789 --keystore-password=123456789 --signer=jhc --keystore-entry-alias=jhc -t '$tmp_files' $patcher_args"

	pr "$cmd"
	if eval "$cmd"; then [ -f "$patched_apk" ]; else
		rm "$patched_apk" 2>/dev/null || :
		return 1
	fi
}

check_sig() {
	local file=$1 pkg_name=$2
	local sig
	if grep -q "$pkg_name" sig.txt; then
		sig=$(java -jar "$APKSIGNER" verify --print-certs "$file" | grep ^Signer | grep SHA-256 | tail -1 | awk '{print $NF}')
		echo "$pkg_name signature: ${sig}"
		grep -qFx "$sig $pkg_name" sig.txt
	fi
}

build_rv_impl() {
	eval "declare -A args=${1#*=}"
	local version="" pkg_name=""
	local mode_arg=${args[build_mode]} version_mode=${args[version]}
	local app_name=${args[app_name]}
	local app_name_l=${app_name,,}
	app_name_l=${app_name_l// /-}
	local table=${args[table]}
	local dl_from=${args[dl_from]}
	local arch=${args[arch]}
	local arch_f="${arch// /}"

	local p_patcher_args=()
	local patch_type patch_flag patch_name custom_arg
	for patch_type in excluded included; do
		patch_flag=--disable
		[ "$patch_type" = included ] && patch_flag=--enable
		while IFS= read -r patch_name; do
			patch_name=${patch_name#\"}
			patch_name=${patch_name%\"}
			[ -n "$patch_name" ] && p_patcher_args+=("$patch_flag" "$patch_name")
		done < <(list_args "${args[${patch_type}_patches]}")
		done
		[ "${args[exclusive_patches]}" = true ] && p_patcher_args+=(--preset none)

		local tried_dl=()
	if [ "${args[pkg_name]}" ]; then
		pkg_name="${args[pkg_name]}"
	else
		for dl_p in "${DL_SRCS[@]}"; do
			if [ -z "${args[${dl_p}_dlurl]}" ]; then continue; fi
			if ! get_"${dl_p}"_resp "${args[${dl_p}_dlurl]}" || ! pkg_name=$(get_"${dl_p}"_pkg_name); then
				args[${dl_p}_dlurl]=""
				epr "ERROR: Could not find ${table} in ${dl_p}"
				continue
			fi
			tried_dl+=("$dl_p")
			dl_from=$dl_p
			break
		done
	fi

	if [ -z "$pkg_name" ]; then
		epr "empty pkg name, not building ${table}."
		return 0
	fi
	pr "Package name of '${table}' is '$pkg_name'"
	case "$version_mode" in
		auto)
			version=$(reseam_supported_version "${args[patches_src]}" "${args[patches_tag]}" "$pkg_name") || {
				epr "Could not read the supported app version from Reseam patches '${args[patches_tag]}'."
				return 1
			}
			if [ -z "$version" ]; then
				epr "Reseam patches '${args[patches_tag]}' do not declare a supported version for '$pkg_name'."
				return 1
			fi
			;;
		experimental)
			epr "Reseam does not support version='experimental'. Set version='auto' or specify a version."
			return 1
			;;
	esac
	local get_latest_ver=false
	if [ "$version_mode" = latest ]; then get_latest_ver=true; else version=${version:-$version_mode}; fi
	if [ "$get_latest_ver" = true ]; then
		if ! isoneof "$dl_from" "${tried_dl[@]}"; then
			if ! get_"${dl_from}"_resp "${args[${dl_from}_dlurl]}"; then
				abort "ERROR: Could not get '${table}' from '${dl_from}'"
			fi
		fi
		pkgvers=$(get_"${dl_from}"_vers)
		version=$(get_highest_ver <<<"$pkgvers") || version=$(head -1 <<<"$pkgvers")
	fi
	if [ -z "$version" ]; then
		epr "empty version, not building ${table}."
		return 0
	fi

	if [ "$mode_arg" = module ]; then
		build_mode_arr=(module)
	elif [ "$mode_arg" = apk ]; then
		build_mode_arr=(apk)
	elif [ "$mode_arg" = both ]; then
		build_mode_arr=(apk module)
	fi

	pr "Choosing version '${version}' for ${table}"
	local version_f=${version// /}
	version_f=${version_f#v}
	local stock_apk="${TEMP_DIR}/${pkg_name}-${version_f}-${arch_f}.apk"
	if [ ! -f "$stock_apk" ]; then
		for dl_p in "${DL_SRCS[@]}"; do
			if [ -z "${args[${dl_p}_dlurl]}" ]; then continue; fi
			pr "Downloading '${table}' from '${dl_p}'"
			if ! isoneof "$dl_p" "${tried_dl[@]}"; then
				if ! get_"${dl_p}"_resp "${args[${dl_p}_dlurl]}"; then
					epr "ERROR: Could not get '${table}' from '${dl_p}'"
					continue
				fi
			fi
			if ! dl_"${dl_p}" "${args[${dl_p}_dlurl]}" "$version" "$stock_apk" "$arch" "${args[dpi]}" "$get_latest_ver"; then
				epr "ERROR: Could not download '${table}' from '${dl_p}' with version '${version}', arch '${arch}', dpi '${args[dpi]}'"
				continue
			fi
			break
		done
		if [ ! -f "$stock_apk" ]; then
			epr "Stock apk not found ($stock_apk)"
			return 0
		fi
	fi

	local sig_op
	if [ -f "${stock_apk}.apkm" ]; then
		rm -rf "${stock_apk}-zip" || :
		unzip -j "${stock_apk}.apkm" -d "${stock_apk}-zip" >/dev/null
		local a="${stock_apk}-zip/base.apk"
		if ! sig_op=$(check_sig "$a" "$pkg_name" 2>&1); then
			epr "Not building $table, apk signature mismatch '$a': $sig_op"
			return 0
		fi
		rm -rf "${stock_apk}-zip" || :
	else
		if ! sig_op=$(check_sig "$stock_apk" "$pkg_name" 2>&1); then
			epr "Not building $table, apk signature mismatch '$stock_apk': $sig_op"
			return 0
		fi
	fi
	local patches_ver=${args[patches_tag]-}
	if [ -z "$patches_ver" ]; then
		patches_ver="${args[ptjar]##*/}"
		patches_ver="${patches_ver%.reseam}"
	fi

	local patcher_args patched_apk build_mode
	local rv_brand_f=${args[rv_brand],,}
	rv_brand_f=${rv_brand_f// /-}
	for build_mode in "${build_mode_arr[@]}"; do
		patcher_args=("${p_patcher_args[@]}")
		pr "Building '${table}' in '$build_mode' mode"
		patched_apk="${TEMP_DIR}/${app_name_l}-${rv_brand_f}-${version_f}-${arch_f}.apk"

		if [ "$build_mode" = "apk" ]; then
			patcher_args+=(--enable "GmsCore support")
			while IFS= read -r custom_arg; do
				patcher_args+=("$custom_arg")
			done < <(jq -r '.[]' <<<"${args[reseam_args]}")
		elif [ "$build_mode" = "module" ]; then
			patcher_args+=(--disable "GmsCore support")
		else
			abort unreachable
		fi

		local apk_output="${BUILD_DIR}/${app_name_l}-${rv_brand_f}-v${version_f}-${arch_f}.apk"
		if [ "${NORB:-}" != true ] || { [ ! -f "$patched_apk" ] && [ ! -f "$apk_output" ]; }; then
			local patch_status=0
			patch_apk "$stock_apk" "$patched_apk" "" "${args[cli]}" "${args[ptjar]}" reseam \
				"${args[reseam_index_url]}" "${patcher_args[@]}" || patch_status=$?
			if [ "$patch_status" -ne 0 ]; then
				epr "Building '${table}' failed!"
				return 0
			fi
		fi
		if [ "$build_mode" = apk ]; then
			if [ "${NORB:-}" != true ] || { [ ! -f "$patched_apk" ] && [ ! -f "$apk_output" ]; }; then
				mv -f "$patched_apk" "$apk_output"
			else
				cp -f "$patched_apk" "$apk_output"
			fi
			pr "Built ${table} (non-root): '${apk_output}'"
			continue
		fi
		local base_template
		base_template=$(mktemp -d -p "$TEMP_DIR")
		cp -a $MODULE_TEMPLATE_DIR/. "$base_template"
		local upj="${table,,}-update.json"

		module_config "$base_template" "$pkg_name" "$version" "$arch"

		module_prop \
			"${args[module_prop_name]}" \
			"${app_name} ${args[rv_brand]}" \
			"${version} (patches ${patches_ver})" \
			"${app_name} ${args[rv_brand]} module" \
			"https://raw.githubusercontent.com/${GITHUB_REPOSITORY-}/update/${upj}" \
			"$base_template"

		local module_output="${app_name_l}-${rv_brand_f}-module-v${version_f}-${arch_f}.zip"
		pr "Packing module ${table}"
		cp -f "$patched_apk" "${base_template}/base.apk"

		if [ "${args[include_stock]}" != "disable" ]; then
			mkdir -p "${base_template}/stock/"
			if [ "${args[include_stock]}" = "merged" ]; then
				cp -f "$stock_apk" "${base_template}/stock/base.apk"
			elif [ "${args[include_stock]}" = "split" ]; then
				if [ ! -f "${stock_apk}.apkm" ]; then
					epr "Cannot include as 'split' because stock apk of $table_name is not a bundle"
					return 0
				fi
				if [ "$arch" = "arm64-v8a" ]; then
					unzip -j "${stock_apk}.apkm" '*.apk' -x '*x86_64.apk' -x '*x86.apk' -x '*armeabi_v7a.apk' -d "${base_template}/stock/" >/dev/null 2>&1
				elif [ "$arch" = "arm-v7a" ]; then
					unzip -j "${stock_apk}.apkm" '*.apk' -x '*x86_64.apk' -x '*x86.apk' -x '*arm64_v8a.apk' -d "${base_template}/stock/" >/dev/null 2>&1
				elif [ "$arch" = "x86" ]; then
					unzip -j "${stock_apk}.apkm" '*.apk' -x '*x86_64.apk' -x '*arm64_v8a.apk' -x '*armeabi_v7a.apk' -d "${base_template}/stock/" >/dev/null 2>&1
				elif [ "$arch" = "x86_64" ]; then
					unzip -j "${stock_apk}.apkm" '*.apk' -x '*x86.apk' -x '*arm64_v8a.apk' -x '*armeabi_v7a.apk' -d "${base_template}/stock/" >/dev/null 2>&1
				else
					unzip -j "${stock_apk}.apkm" '*.apk' -x '*x86_64.apk' -x '*x86.apk' -d "${base_template}/stock/" >/dev/null 2>&1
				fi
			fi
		fi

		pushd >/dev/null "$base_template" || abort "Module template dir not found"
		zip -"$COMPRESSION_LEVEL" -FSqr "${CWD}/${BUILD_DIR}/${module_output}" .
		popd >/dev/null || :
		pr "Built ${table} (root): '${BUILD_DIR}/${module_output}'"
	done
	BUILD_RV_PATCH_SUCCESS=true
}

build_rv() {
	eval "declare -A args=${1#*=}"
	local table=${args[table]} patches_ver
	BUILD_RV_PATCH_SUCCESS=false
	build_rv_impl "$1"
	if [ "$BUILD_RV_PATCH_SUCCESS" = true ]; then
		patches_ver=${args[patches_tag]-}
		if [ -z "$patches_ver" ]; then
			patches_ver="${args[ptjar]##*/}"
			patches_ver="${patches_ver%.mpp}"
			patches_ver="${patches_ver#patches-}"
		fi
		log "${table}, ${patches_ver}"
	else
		log_failed_build "$table" "${args[patches_src]}" "${args[patches_ver]}"
	fi
}

list_args() { tr -d '\t\r' <<<"$1" | tr -s ' ' | sed 's/" "/"\n"/g' | sed 's/\([^"]\)"\([^"]\)/\1'\''\2/g' | grep -v '^$' || :; }
join_args() { list_args "$1" | sed "s/^/${2} /" | paste -sd " " - || :; }

module_config() {
	local ma=""
	if [ "$4" = "arm64-v8a" ]; then
		ma="arm64"
	elif [ "$4" = "arm-v7a" ]; then
		ma="arm"
	fi
	echo "PKG_NAME=$2
PKG_VER=$3
MODULE_ARCH=$ma" >"$1/config"
}
module_prop() {
	echo "id=${1}
name=${2}
version=v${3}
versionCode=${NEXT_VER_CODE}
author=j-hc, Tenn888
description=${4}" >"${6}/module.prop"

	if [ "$ENABLE_MODULE_UPDATE" = true ]; then echo "updateJson=${5}" >>"${6}/module.prop"; fi
}
