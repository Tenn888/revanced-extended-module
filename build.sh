#!/usr/bin/env bash

set -euo pipefail
shopt -s nullglob

source utils.sh

trap "abort" INT

if [ "${1-}" = "clean" ]; then
	rm -r "$TEMP_DIR" "$BUILD_DIR" build.md
	exit 0
fi

jq --version >/dev/null || abort "\`jq\` is not installed. install it with 'apt install jq' or equivalent"
java --version >/dev/null || abort "\`java\` is not installed. install it with 'apt install openjdk-21-jre' or equivalent"
zip --version >/dev/null || abort "\`zip\` is not installed. install it with 'apt install zip' or equivalent"

set_prebuilts

vtf() { if ! isoneof "${1}" "true" "false"; then abort "ERROR: '${1}' is not a valid option for '${2}': only true or false is allowed"; fi; }

# -- Main config --
toml_prep "${1:-config.toml}" || abort "could not find config file '${1:-config.toml}'\n\tUsage: $0 <config.toml>"
main_config_t=$(toml_get_table_main)
COMPRESSION_LEVEL=$(toml_get "$main_config_t" compression-level) || COMPRESSION_LEVEL="9"
if ! PARALLEL_JOBS=$(toml_get "$main_config_t" parallel-jobs); then
	if [ "$OS" = Android ]; then PARALLEL_JOBS=1; else PARALLEL_JOBS=$(nproc); fi
fi
PARALLEL_JOBS=1 # TODO: multiple jobs were broken by recent cli versions. and i cant bother to fix it so instead, i disable it.
REMOVE_RV_INTEGRATIONS_CHECKS=$(toml_get "$main_config_t" remove-rv-integrations-checks) || REMOVE_RV_INTEGRATIONS_CHECKS="true"
DEF_PATCHES_VER=$(toml_get "$main_config_t" patches-version) || DEF_PATCHES_VER="latest"
DEF_CLI_VER=$(toml_get "$main_config_t" cli-version) || DEF_CLI_VER="latest"
DEF_PATCHES_SRC=$(toml_get "$main_config_t" patches-source) || DEF_PATCHES_SRC="MorpheApp/morphe-patches"
DEF_CLI_SRC=$(toml_get "$main_config_t" cli-source) || DEF_CLI_SRC="MorpheApp/morphe-cli"
DEF_RV_BRAND=$(toml_get "$main_config_t" rv-brand) || DEF_RV_BRAND="Morphe"
mkdir -p "$TEMP_DIR" "$BUILD_DIR"

if [ "${2-}" = "--config-update" ]; then
	config_update
	exit 0
fi

: >"${TEMP_DIR}/failed-patch-sources"
if [ -z "${PREVIOUS_BUILD_LOG-}" ]; then
	PREVIOUS_BUILD_LOG="${TEMP_DIR}/previous-build.md"
	if [ -f build.md ]; then
		cp -f build.md "$PREVIOUS_BUILD_LOG"
	else
		: >"$PREVIOUS_BUILD_LOG"
	fi
elif [ ! -f "$PREVIOUS_BUILD_LOG" ]; then
	: >"$PREVIOUS_BUILD_LOG"
fi

: >build.md
ENABLE_MODULE_UPDATE=$(toml_get "$main_config_t" enable-module-update) || ENABLE_MODULE_UPDATE=true
if [ "$ENABLE_MODULE_UPDATE" = true ] && [ -z "${GITHUB_REPOSITORY-}" ]; then
	pr "You are building locally. Module updates will not be enabled."
	ENABLE_MODULE_UPDATE=false
fi
if ((COMPRESSION_LEVEL > 9)) || ((COMPRESSION_LEVEL < 0)); then abort "compression-level must be within 0-9"; fi

rm -rf module/bin/*/tmp.*

mkdir -p ${MODULE_TEMPLATE_DIR}/bin/arm64 ${MODULE_TEMPLATE_DIR}/bin/arm ${MODULE_TEMPLATE_DIR}/bin/x86 ${MODULE_TEMPLATE_DIR}/bin/x64
gh_dl "${MODULE_TEMPLATE_DIR}/bin/arm64/cmpr" "https://github.com/j-hc/cmpr/releases/latest/download/cmpr-arm64-v8a"
gh_dl "${MODULE_TEMPLATE_DIR}/bin/arm/cmpr" "https://github.com/j-hc/cmpr/releases/latest/download/cmpr-armeabi-v7a"
gh_dl "${MODULE_TEMPLATE_DIR}/bin/x86/cmpr" "https://github.com/j-hc/cmpr/releases/latest/download/cmpr-x86"
gh_dl "${MODULE_TEMPLATE_DIR}/bin/x64/cmpr" "https://github.com/j-hc/cmpr/releases/latest/download/cmpr-x86_64"

idx=0
BUILD_METADATA='{"patches":{},"cli":{}}'
HAS_RESEAM=false
HAS_RVX=false
for table_name in $(toml_get_table_names); do
	if [ -z "$table_name" ]; then continue; fi
	t=$(toml_get_table "$table_name")
	enabled=$(toml_get "$t" enabled) || enabled=true
	vtf "$enabled" "enabled"
	if [ "$enabled" = false ]; then continue; fi
	if ((idx >= PARALLEL_JOBS)); then
		wait -n
		idx=$((idx - 1))
	fi

	declare -A app_args=()
	patcher=$(toml_get "$t" patcher) || patcher=revanced
	reseam_index_url=""
	if ! isoneof "$patcher" revanced reseam; then
		abort "ERROR: patcher '${patcher}' is not valid for '${table_name}': use 'revanced' or 'reseam'"
	fi
	patches_src=$(toml_get "$t" patches-source) || {
		if [ "$patcher" = reseam ]; then patches_src="Reseam/patches"; else patches_src=$DEF_PATCHES_SRC; fi
	}
	if ! patches_ver=$(toml_get "$t" patches-version); then
		if [ "$patcher" = reseam ]; then patches_ver=latest; else patches_ver=$DEF_PATCHES_VER; fi
	fi
	prebuilts_fn=get_prebuilts
	prebuilts_error="Could not get prebuilts"
	if [ "$patcher" = reseam ]; then
		HAS_RESEAM=true
		cli_src=$(toml_get "$t" reseam-cli-source) || cli_src="Reseam/reseam"
		cli_ver=$(toml_get "$t" reseam-cli-version) || cli_ver="latest"
		prebuilts_fn=get_reseam_prebuilts
		prebuilts_error="Could not get Reseam CLI and bundle"
		reseam_index_url=$(toml_get "$t" reseam-index-url) || reseam_index_url="https://api.reseam.app/patches.json"
		[[ "$reseam_index_url" == https://* ]] || abort --silent
		jq -e '(.["reseam-args"] // []) | (type == "array" and all(.[]; type == "string"))' <<<"$t" >/dev/null ||
			abort --silent
		[ -z "$(toml_get "$t" patcher-args || :)" ] ||
			abort --silent
		jq -e 'any((.["reseam-args"] // [])[]; startswith("--bundle") or startswith("--trust") or startswith("--output") or startswith("--keystore") or startswith("--key") or startswith("--cert") or startswith("--abi"))' <<<"$t" >/dev/null &&
			abort --silent
	else
		HAS_RVX=true
		cli_src=$(toml_get "$t" cli-source) || cli_src=$DEF_CLI_SRC
		cli_ver=$(toml_get "$t" cli-version) || cli_ver=$DEF_CLI_VER
	fi
	if ! PREBUILTS="$("$prebuilts_fn" "$cli_src" "$cli_ver" "$patches_src" "$patches_ver")"; then
		epr "$prebuilts_error"
		log_failed_build "$table_name" "$patches_src" "$patches_ver"
		continue
	fi
	if [ "$patcher" = reseam ]; then
		read -r cli_jar cli_tag patches_jar patches_tag <<<"$PREBUILTS"
	else
		read -r patches_jar patches_tag cli_jar cli_tag <<<"$PREBUILTS"
	fi

	patches_key="${patches_src}@${patches_ver}"
	cli_key="${cli_src}@${cli_ver}"
	BUILD_METADATA=$(jq \
		--arg patches_key "$patches_key" \
		--arg patches_tag "$patches_tag" \
		--arg patches_asset "$(basename "$patches_jar")" \
		--arg patches_releases "https://github.com/${patches_src}/releases" \
		--arg cli_key "$cli_key" \
		--arg cli_tag "$cli_tag" \
		--arg cli_asset "$(basename "$cli_jar")" \
		--arg cli_releases "https://github.com/${cli_src}/releases" \
		'.patches[$patches_key] = {version: $patches_tag, asset: $patches_asset, releases: $patches_releases}
		| .cli[$cli_key] = {version: $cli_tag, asset: $cli_asset, releases: $cli_releases}' \
		<<<"$BUILD_METADATA")
	app_args[cli]=$cli_jar
	app_args[ptjar]=$patches_jar
	app_args[patches_src]=$patches_src
	app_args[patches_ver]=$patches_ver
	app_args[patches_tag]=$patches_tag
	app_args[patcher]=$patcher
	app_args[reseam_index_url]=${reseam_index_url-}
	app_args[reseam_args]=$(jq -c '.["reseam-args"] // []' <<<"$t")
	app_args[rv_brand]=$(toml_get "$t" rv-brand) || {
		if [ "$patcher" = reseam ]; then app_args[rv_brand]=Reseam; else app_args[rv_brand]=$DEF_RV_BRAND; fi
	}

	app_args[excluded_patches]=$(toml_get "$t" excluded-patches) || app_args[excluded_patches]=""
	if [ -n "${app_args[excluded_patches]}" ] && [[ ${app_args[excluded_patches]} != *'"'* ]]; then abort "patch names inside excluded-patches must be quoted"; fi
	app_args[included_patches]=$(toml_get "$t" included-patches) || app_args[included_patches]=""
	if [ -n "${app_args[included_patches]}" ] && [[ ${app_args[included_patches]} != *'"'* ]]; then abort "patch names inside included-patches must be quoted"; fi
	app_args[exclusive_patches]=$(toml_get "$t" exclusive-patches) && vtf "${app_args[exclusive_patches]}" "exclusive-patches" || app_args[exclusive_patches]=false
	app_args[version]=$(toml_get "$t" version) || app_args[version]="auto"
	app_args[app_name]=$(toml_get "$t" app-name) || app_args[app_name]=$table_name
	app_args[patcher_args]=$(toml_get "$t" patcher-args) || app_args[patcher_args]=""
	app_args[table]=$table_name
	app_args[build_mode]=$(toml_get "$t" build-mode) && {
		if ! isoneof "${app_args[build_mode]}" both apk module; then
			abort "ERROR: build-mode '${app_args[build_mode]}' is not a valid option for '${table_name}': only 'both', 'apk' or 'module' is allowed"
		fi
	} || app_args[build_mode]=apk
	app_args[include_stock]=$(toml_get "$t" include-stock) && {
		if ! isoneof "${app_args[include_stock]}" disable merged split; then
			abort "ERROR: include-stock '${app_args[include_stock]}' is not a valid option for '${table_name}': only 'disable', 'merged' or 'split' is allowed"
		fi
	} || app_args[include_stock]=merged

	for dl_from in "${DL_SRCS[@]}"; do
		if app_args[${dl_from}_dlurl]=$(toml_get "$t" "${dl_from}-dlurl"); then
			app_args[${dl_from}_dlurl]=${app_args[${dl_from}_dlurl]%/}
			app_args[${dl_from}_dlurl]=${app_args[${dl_from}_dlurl]%download}
			app_args[${dl_from}_dlurl]=${app_args[${dl_from}_dlurl]%/}
			app_args[dl_from]=${dl_from}
		else
			app_args[${dl_from}_dlurl]=""
		fi
	done
	if [ -z "${app_args[dl_from]-}" ]; then abort "ERROR: no 'dlurl' option was set for '$table_name'. (${DL_SRCS[*]})"; fi
	app_args[arch]=$(toml_get "$t" arch) || app_args[arch]="all"
	if ! isoneof "${app_args[arch]}" "both" "all" "arm64-v8a" "arm-v7a" "x86_64" "x86"; then
		abort "wrong arch '${app_args[arch]}' for '$table_name'"
	fi

	app_args[pkg_name]=$(toml_get "$t" pkg-name) || app_args[pkg_name]=""
	app_args[dpi]=$(toml_get "$t" dpi) || app_args[dpi]=""
	table_name_f=${table_name,,}
	table_name_f=${table_name_f// /-}
	app_args[module_prop_name]=$(toml_get "$t" module-prop-name) || app_args[module_prop_name]="${table_name_f}-jhc"

	if [ "${app_args[arch]}" = both ]; then
		app_args[table]="$table_name (arm64-v8a)"
		app_args[arch]="arm64-v8a"
		module_prop_name_b=${app_args[module_prop_name]}
		app_args[module_prop_name]="${module_prop_name_b}-arm64"
		idx=$((idx + 1))
		build_rv "$(declare -p app_args)" &
		app_args[table]="$table_name (arm-v7a)"
		app_args[arch]="arm-v7a"
		app_args[module_prop_name]="${module_prop_name_b}-arm"
		if ((idx >= PARALLEL_JOBS)); then
			wait -n
			idx=$((idx - 1))
		fi
		idx=$((idx + 1))
		build_rv "$(declare -p app_args)" &
	else
		if [ "${app_args[arch]}" = "arm64-v8a" ]; then
			app_args[module_prop_name]="${app_args[module_prop_name]}-arm64"
		elif [ "${app_args[arch]}" = "arm-v7a" ]; then
			app_args[module_prop_name]="${app_args[module_prop_name]}-arm"
		fi
		idx=$((idx + 1))
		build_rv "$(declare -p app_args)" &
	fi
done
wait
if [ -s "${TEMP_DIR}/failed-patch-sources" ]; then
	while IFS= read -r failed_patch_key; do
		BUILD_METADATA=$(jq --arg key "$failed_patch_key" 'del(.patches[$key])' <<<"$BUILD_METADATA")
	done < <(sort -u "${TEMP_DIR}/failed-patch-sources")
fi
rm -f "${TEMP_DIR}/failed-patch-sources"
format_build_log
_clean_tmp
if [ -z "$(ls -A1 "${BUILD_DIR}")" ]; then abort "All builds failed."; fi
printf '%s\n' "$BUILD_METADATA" >build-meta.json

if [ "$HAS_RVX" = true ]; then
	log "\nInstall [Microg RE](https://github.com/MorpheApp/MicroG-RE/releases) for Non-Root YouTube and YT Music APKs with RVX patches"
fi
if [ "$HAS_RESEAM" = true ]; then
	log "Install [MicroG](https://github.com/Reseam/gmscore/releases) for Non-Root YouTube and YT Music APKs with Reseam patches"
fi
log "Install [zygisk-detach](https://github.com/j-hc/zygisk-detach/releases) to detach YouTube and YT Music modules from Play Store"
if [ "$HAS_RVX" = true ]; then
	log "Patches: [RVX](https://github.com/anddea/revanced-patches)"
fi
if [ "$HAS_RESEAM" = true ]; then
	log "Patches: [Reseam](https://github.com/Reseam/patches)"
fi
if [ "$HAS_RVX" = true ]; then
	log "CLI: [Morphe](https://github.com/MorpheApp/morphe-desktop)"
fi
if [ "$HAS_RESEAM" = true ]; then
	log "CLI: [Reseam](https://github.com/Reseam/reseam)"
fi
log "\n[revanced-extended-module](https://github.com/Tenn888/revanced-extended-module)\n"

SKIPPED=$(cat "$TEMP_DIR"/skipped 2>/dev/null || :)
if [ -n "$SKIPPED" ]; then
	log "\nSkipped:"
	log "$SKIPPED"
fi

merge_build_log
pr "Done"
