#!/bin/sh
# Lanbird를 현재 사용자 계정의 앱 메뉴에 등록함 (관리자 권한 불필요, 압축을 푼 폴더에서 실행해야 함)
# 등록 해제: ./install.sh --uninstall (폴더 위치를 옮기면 다시 실행해야 함)
set -eu
here=$(cd "$(dirname "$0")" && pwd)
data="${XDG_DATA_HOME:-$HOME/.local/share}"
app_id=com.yonghun0310.intragram
sizes="16 24 32 48 64 128 256 512"
# 1.0.3까지는 아이콘 이름이 intragram이었음. 설치·해제 때 옛 아이콘을 지움
for size in $sizes; do
  rm -f "$data/icons/hicolor/${size}x${size}/apps/intragram.png"
done

if [ "${1:-}" = "--uninstall" ]; then
  rm -f "$data/applications/$app_id.desktop"
  for size in $sizes; do
    rm -f "$data/icons/hicolor/${size}x${size}/apps/lanbird.png"
  done
  echo "Lanbird is no longer in the app menu."
  exit 0
fi

for size in $sizes; do
  src="$here/share/icons/hicolor/${size}x${size}/apps/lanbird.png"
  [ -f "$src" ] || continue
  mkdir -p "$data/icons/hicolor/${size}x${size}/apps"
  cp "$src" "$data/icons/hicolor/${size}x${size}/apps/lanbird.png"
done

# 메뉴 항목이 PATH가 아니라 이 폴더의 실행 파일을 직접 부르게 Exec를 절대 경로로 바꿈
# 경로에 | 나 " 가 있으면 sed 치환이 깨지므로 다른 경로로 옮겨서 실행해야 함
mkdir -p "$data/applications"
sed "s|^Exec=.*|Exec=\"$here/lanbird\"|" \
  "$here/share/applications/$app_id.desktop" > "$data/applications/$app_id.desktop"

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$data/applications" || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t "$data/icons/hicolor" || true
fi
echo "Lanbird is in your app menu. Run ./install.sh --uninstall to remove it."
