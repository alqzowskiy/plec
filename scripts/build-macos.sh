#!/bin/sh
set -eu

if ! command -v cargo >/dev/null 2>&1; then
    . "$HOME/.cargo/env"
fi

repository_root=$(cd "$(dirname "$0")/.." && pwd)
app_root="$repository_root/apps/macos"
staging_root="$app_root/build"
universal_dir="$staging_root/universal"
bindings_dir="$staging_root/bindings"
xcframework_headers_dir="$staging_root/xcframework-headers"
staged_xcframework_dir="$staging_root/xcframework"
derived_data_dir="$staging_root/DerivedData"
distribution_dir="$repository_root/dist"

rust_targets="${PLEC_RUST_TARGETS:-aarch64-apple-darwin x86_64-apple-darwin}"
ffi_library_file=libplec_ffi.a
helper_binary_file=plec-mcp
ffi_module_name=PlecFFI
swift_bindings_file=PlecCore.swift
xcframework_name="$ffi_module_name.xcframework"
xcframework_path="$app_root/Frameworks/$xcframework_name"
configuration="${PLEC_CONFIGURATION:-Release}"

export MACOSX_DEPLOYMENT_TARGET=15.0

replace_file_if_changed() {
    candidate_file=$1
    destination_file=$2
    if ! cmp -s "$candidate_file" "$destination_file"; then
        mkdir -p "$(dirname "$destination_file")"
        cp "$candidate_file" "$destination_file"
        echo "updated $destination_file"
    fi
}

list_files_relative_to() {
    (cd "$1" 2>/dev/null && find . -type f | sed 's|^\./||' | sort)
}

sync_directory_by_content() {
    source_dir=$1
    destination_dir=$2
    if [ "$(list_files_relative_to "$source_dir")" != "$(list_files_relative_to "$destination_dir")" ]; then
        rm -rf "$destination_dir"
        mkdir -p "$(dirname "$destination_dir")"
        cp -R "$source_dir" "$destination_dir"
        echo "replaced $destination_dir"
        return
    fi
    list_files_relative_to "$source_dir" | while IFS= read -r relative_path; do
        replace_file_if_changed "$source_dir/$relative_path" "$destination_dir/$relative_path"
    done
}

build_rust_for_every_target() {
    for rust_target in $rust_targets; do
        rustup target add "$rust_target" >/dev/null
        cargo build \
            --manifest-path "$repository_root/Cargo.toml" \
            --release \
            --locked \
            --target "$rust_target" \
            --package plec-ffi \
            --package plec-mcp
    done
}

create_universal_binary() {
    artifact_file=$1
    set --
    for rust_target in $rust_targets; do
        set -- "$@" "$repository_root/target/$rust_target/release/$artifact_file"
    done
    mkdir -p "$universal_dir"
    lipo -create "$@" -output "$universal_dir/$artifact_file.candidate"
    replace_file_if_changed "$universal_dir/$artifact_file.candidate" "$universal_dir/$artifact_file"
    rm "$universal_dir/$artifact_file.candidate"
    lipo -info "$universal_dir/$artifact_file"
}

generate_swift_bindings() {
    rm -rf "$bindings_dir"
    mkdir -p "$bindings_dir"
    cargo run \
        --manifest-path "$repository_root/Cargo.toml" \
        --quiet \
        --locked \
        --package uniffi-bindgen \
        -- generate \
        --language swift \
        --no-format \
        --out-dir "$bindings_dir" \
        "$universal_dir/$ffi_library_file"
    replace_file_if_changed "$bindings_dir/$swift_bindings_file" "$app_root/Generated/$swift_bindings_file"
}

lay_out_xcframework_headers() {
    rm -rf "$xcframework_headers_dir"
    mkdir -p "$xcframework_headers_dir/$ffi_module_name"
    cp "$bindings_dir/$ffi_module_name.h" "$xcframework_headers_dir/$ffi_module_name/$ffi_module_name.h"
    cp "$bindings_dir/$ffi_module_name.modulemap" "$xcframework_headers_dir/$ffi_module_name/module.modulemap"
}

create_xcframework() {
    rm -rf "$staged_xcframework_dir"
    mkdir -p "$staged_xcframework_dir"
    xcodebuild -create-xcframework \
        -library "$universal_dir/$ffi_library_file" \
        -headers "$xcframework_headers_dir" \
        -output "$staged_xcframework_dir/$xcframework_name"
    sync_directory_by_content "$staged_xcframework_dir/$xcframework_name" "$xcframework_path"
}

stage_helper_for_bundle() {
    replace_file_if_changed "$universal_dir/$helper_binary_file" "$app_root/Helpers/$helper_binary_file"
    chmod +x "$app_root/Helpers/$helper_binary_file"
}

generate_xcode_project() {
    xcodegen generate --quiet --spec "$app_root/project.yml" --project "$app_root"
}

build_app() {
    xcodebuild \
        -project "$app_root/Plec.xcodeproj" \
        -scheme Plec \
        -configuration "$configuration" \
        -destination "generic/platform=macOS" \
        -derivedDataPath "$derived_data_dir" \
        -quiet \
        CODE_SIGN_IDENTITY=- \
        build
}

publish_app() {
    built_app="$derived_data_dir/Build/Products/$configuration/Plec.app"
    rm -rf "$distribution_dir/Plec.app"
    mkdir -p "$distribution_dir"
    cp -R "$built_app" "$distribution_dir/Plec.app"
    codesign --verify --deep --strict "$distribution_dir/Plec.app"
    echo "built $distribution_dir/Plec.app ($configuration)"
}

build_rust_for_every_target
create_universal_binary "$ffi_library_file"
create_universal_binary "$helper_binary_file"
generate_swift_bindings
lay_out_xcframework_headers
create_xcframework
stage_helper_for_bundle

if [ "${1:-}" != "--skip-app" ]; then
    generate_xcode_project
    build_app
    publish_app
fi
