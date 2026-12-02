#!/bin/bash
set -euo pipefail

styles_dir="app/javascript/styles"
source_tmp="$(mktemp -d)"; trap 'rm -rf "$source_tmp"' EXIT

mkdir -p "$styles_dir" config/locales

# Mastodon Bird UI
bird_ui_dir="$styles_dir/mastodon-bird-ui"
bird_ui_tmp="$source_tmp/bird-ui"
mkdir -p "$bird_ui_tmp"
curl --fail --silent --show-error --location --retry 2 --output "$bird_ui_tmp/source.tar.gz" "https://codeload.github.com/rollecode/mastodon-bird-ui/tar.gz/refs/tags/4.7.3-2026-10-11"
printf '%s  %s\n' 345492d7c8882a6ffbff9b1db2fe18ea0272e86531b8da0bb03de605880b6140 "$bird_ui_tmp/source.tar.gz" | sha256sum --check
tar -xzf "$bird_ui_tmp/source.tar.gz" --strip-components=1 -C "$bird_ui_tmp"
mkdir -p "$bird_ui_dir"
cp "$bird_ui_tmp/src/_index.scss" "$bird_ui_dir/_index.scss"
for dir in variables components components/profile components/profile/icons layouts micro-interactions variants; do
  mkdir -p "$bird_ui_dir/$dir"
  cp "$bird_ui_tmp/src/$dir/"_*.scss "$bird_ui_dir/$dir/"
done

# Give reaction rows the same avatar gutter as the status actions.
sed -i -E '
  /\[dir="rtl"\] \.status__action-bar,$/a\  [dir="rtl"] .status .wxw-reaction-row,
  /\[dir="rtl"\]/!s/\.status__action-bar(,| \{)$/:is(.status__action-bar, .wxw-reaction-row)\1/
' "$bird_ui_dir/components/_status-layout.scss" "$bird_ui_dir/components/_threaded-lines.scss"

# Scroll the desktop pane and lay out trends below the full menu.
sed -i '/^  @media screen and (width >= 760px) and (height >= 800px) {$/,/^  }$/ {
  /\.columns-area__panels__pane__inner,$/d
  /overflow: visible;/i\      min-height: max-content;
}' "$bird_ui_dir/components/_navigation-panel.scss"

# Only the single-column sidebar can extend into the gutter beside it.
sed -i '/^    \.navigation-panel {$/ {
  N
  s/\.navigation-panel {\n      margin-right: -20px;/.columns-area__panels__pane--navigational &\n    }\n\n    .navigation-panel {/
}' "$bird_ui_dir/components/_list-panel.scss"

# Let translated titles wrap and keep the toggle's full hit area.
sed -i '/^    \.column-link {$/,/^    }$/ {
  /order: 1;/a\      min-inline-size: 0;\n      white-space: normal;\n      overflow-wrap: anywhere;
}
/^    \.icon-button {$/,/^    }$/ {
  s/position: absolute;/flex: none;/
  /^      right: 0;$/d
}' "$bird_ui_dir/components/_navigation-ordering.scss"
# Order the list group, leaving the title and toggle in their own order.
sed -i '/^    \.navigation-panel__list-panel,$/ { N; s|,\n    \.column-link\[href="/lists"\] {$| {|; }' "$bird_ui_dir/layouts/_mobile.scss"

# Tangerine Neue
tangerine_tmp="$source_tmp/tangerine"
mkdir -p "$tangerine_tmp"
curl --fail --silent --show-error --location --retry 2 --output "$tangerine_tmp/source.tar.gz" "https://codeload.github.com/mattbirchler/Tangerine-Neue-for-Mastodon/tar.gz/refs/tags/2.6.6"
printf '%s  %s\n' 6313d0210aa90b5589318a02ec1bee49bd2a2feede272ad531fb6e2ff293d433 "$tangerine_tmp/source.tar.gz" | sha256sum --check
tar -xzf "$tangerine_tmp/source.tar.gz" --strip-components=1 -C "$tangerine_tmp"
tangerine_theme_files=("$tangerine_tmp/mastodon/app/javascript/styles"/tangerineui*/tangerineui*.scss)
test "${#tangerine_theme_files[@]}" -eq 5
for tangerine_theme_file in "${tangerine_theme_files[@]}"; do
  # Tangerine already indents the whole status in threads and notifications.
  sed -i -E '/^\.app-body \.(status--in-thread|notification-ungrouped)$/,/^}/{
    s/\.status__action-bar,/:is(.status__action-bar, .status__content__read-more-button, .wxw-reaction-row),/
  }' "$tangerine_theme_file"

  # Show only the active announcement slide.
  awk 'p == ".app-body .announcements {" && $0 == "    overflow: visible;" { found++ } { p = $0 } END { exit found == 1 ? 0 : 1 }' "$tangerine_theme_file"
  sed -i '/^\.app-body \.announcements {$/ { N; s/\n    overflow: visible;$/\n    overflow: hidden;/; }' "$tangerine_theme_file"
  awk 'p == ".app-body .announcements {" && $0 == "    overflow: hidden;" { found++ } { p = $0 } END { exit found == 1 ? 0 : 1 }' "$tangerine_theme_file"
done
cp -R "$tangerine_tmp/mastodon/app/javascript/styles/." "$styles_dir/"
cp "$tangerine_tmp/mastodon/config/locales/tangerineui.yml" config/locales/tangerineui.yml

cp "$bird_ui_tmp/LICENSE" "$bird_ui_dir/LICENSE"
cp "$tangerine_tmp/LICENSE" "$styles_dir/tangerineui/LICENSE"
