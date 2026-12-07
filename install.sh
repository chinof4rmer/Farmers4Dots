#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
#  Farmers4Dots — instalador de mis dotfiles + DarkShadowShell
#
#  Estructura esperada del repo:
#    install.sh        <- este script
#    selection.conf    <- lo genera la opción "Config" (haz commit de él)
#    dots/<app>/       <- se copia a  ~/.config/<app>/   (kitty, fastfetch, niri...)
#    home/             <- (opcional) se copia a ~/       (.zshrc, .gitconfig...)
#
#  Uso:
#    ./install.sh              menú interactivo
#    ./install.sh --all        instala todo sin menú
#    ./install.sh --custom     instala lo guardado en selection.conf sin menú
#    ./install.sh --dry-run    (combinable) muestra lo que haría sin tocar nada
# ─────────────────────────────────────────────────────────────────────────────

set -uo pipefail   # sin -e a propósito: un fallo suelto no debe matar el menú

# ── Ajustes ──────────────────────────────────────────────────────────────────
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTS_DIR="$REPO_DIR/dots"
HOME_SRC="$REPO_DIR/home"
SELECTION_FILE="$REPO_DIR/selection.conf"

SHELL_REPO="https://github.com/shadowww-dev/DarkShadowShell"
SHELL_DIR="$HOME/shadows-shell"
# Opciones que se le pasan al install.sh de DarkShadowShell.
# Quita --yes si prefieres que te haga sus preguntas.
SHELL_ARGS=(--wm=niri --yes)

BACKUP_DIR="$HOME/.config/farmers4dots-backup-$(date +%Y%m%d-%H%M%S)"

# ── Programas ────────────────────────────────────────────────────────────────
# Para añadir uno nuevo: una línea aquí y ya sale en el menú Config.
#   id | nombre | paquete repos oficiales | paquete AUR | id Flatpak
# Se prueba en ese orden: repos oficiales → AUR → Flatpak (último recurso, porque
# las apps en Flatpak guardan su config en ~/.var/app y la shell puede no verla).
PKG_TABLE=(
  "zen-browser|Zen Browser||zen-browser-bin|app.zen_browser.zen"
  "spotify|Spotify|spotify-launcher|spotify|com.spotify.Client"
  "vscodium|VSCodium||vscodium-bin|com.vscodium.codium"
  "vesktop|Vesktop (Discord)|vesktop|vesktop-bin|dev.vencord.Vesktop"
)
PKG_IDS=()
declare -A PKG_NAME=() PKG_REPO=() PKG_AUR=() PKG_FLATPAK=()
for _row in "${PKG_TABLE[@]}"; do
  IFS='|' read -r _id _name _repo _aur _fp <<< "$_row"
  PKG_IDS+=("$_id"); PKG_NAME[$_id]=$_name; PKG_REPO[$_id]=$_repo
  PKG_AUR[$_id]=$_aur; PKG_FLATPAK[$_id]=$_fp
done
unset _row _id _name _repo _aur _fp

# ── Colores ──────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  C_OK=$'\e[32m'; C_WARN=$'\e[33m'; C_ERR=$'\e[31m'; C_DIM=$'\e[2m'
  C_BOLD=$'\e[1m'; C_RST=$'\e[0m'
else
  C_OK=""; C_WARN=""; C_ERR=""; C_DIM=""; C_BOLD=""; C_RST=""
fi

info() { printf '%s==>%s %s\n' "$C_OK" "$C_RST" "$*"; }
warn() { printf '%s[!]%s %s\n' "$C_WARN" "$C_RST" "$*"; }
err()  { printf '%s[x]%s %s\n' "$C_ERR" "$C_RST" "$*" >&2; }

# ── Estado ───────────────────────────────────────────────────────────────────
DRY_RUN=0
MODE=menu
declare -A SEL=()
COMPONENTS=()
FAILED=()

run() {
  if ((DRY_RUN)); then
    printf '  %s[dry-run]%s %s\n' "$C_DIM" "$C_RST" "$*"
  else
    "$@"
  fi
}

# ── Banner ───────────────────────────────────────────────────────────────────
banner() {
  [[ -t 1 ]] && clear
  local colors=(140 176 212 215 214)   # degradado GTA VI: lila → rosa → naranja
  local lines=(
    "█████  ███  ████  █   █ █████ ████   ████    █  ████   ███  █████  ████"
    "█     █   █ █   █ ██ ██ █     █   █ █       ██  █   █ █   █   █   █    "
    "████  █████ ████  █ █ █ ████  ████   ███   █ █  █   █ █   █   █    ███ "
    "█     █   █ █  █  █   █ █     █  █      █ █████ █   █ █   █   █       █"
    "█     █   █ █   █ █   █ █████ █   █ ████     █  ████   ███    █   ████ "
  )
  echo
  local i
  for i in "${!lines[@]}"; do
    if [[ -t 1 ]]; then
      printf '  \e[38;5;%sm%s\e[0m\n' "${colors[$i]}" "${lines[$i]}"
    else
      printf '  %s\n' "${lines[$i]}"
    fi
  done
  printf '\n  %s· CachyOS / Arch · Niri%s\n' "$C_DIM" "$C_RST"
  ((DRY_RUN)) && printf '  %s*** MODO DRY-RUN: no se cambia nada ***%s\n' "$C_WARN" "$C_RST"
  echo
}

# ── Componentes ──────────────────────────────────────────────────────────────
# Orden de instalación: primero la shell, luego los programas y al final tus
# dotfiles (así los tuyos machacan a los que trae DarkShadowShell y no al revés).
discover_components() {
  shopt -s nullglob
  COMPONENTS=(shell "${PKG_IDS[@]}")
  local d
  for d in "$DOTS_DIR"/*/; do
    COMPONENTS+=("dots:$(basename "$d")")
  done
  [[ -d $HOME_SRC ]] && COMPONENTS+=(home)
  shopt -u nullglob
}

label() {
  case $1 in
    shell)       echo "DarkShadowShell (Quickshell + Niri)" ;;
    home)        echo "Archivos de ~  (.zshrc, .gitconfig...)" ;;
    dots:*)      echo "Dotfiles: ${1#dots:}" ;;
    *)           echo "${PKG_NAME[$1]:-$1}" ;;
  esac
}

load_selection() {
  SEL=()
  [[ -f $SELECTION_FILE ]] || return 0
  local line
  while IFS= read -r line; do
    [[ -n $line ]] && SEL["$line"]=1
  done < "$SELECTION_FILE"
}

save_selection() {
  : > "$SELECTION_FILE"
  local c
  for c in "${COMPONENTS[@]}"; do
    [[ ${SEL[$c]:-0} == 1 ]] && echo "$c" >> "$SELECTION_FILE"
  done
  info "Selección guardada en $SELECTION_FILE"
}

select_all() {
  local c
  for c in "${COMPONENTS[@]}"; do SEL["$c"]=1; done
}

count_selected() {
  local n=0 c
  for c in "${COMPONENTS[@]}"; do [[ ${SEL[$c]:-0} == 1 ]] && ((n++)); done
  echo "$n"
}

# ── 1) Config ────────────────────────────────────────────────────────────────
config_menu() {
  load_selection
  local ans i c mark
  while true; do
    banner
    echo "  ${C_BOLD}Config${C_RST} — Marca lo que desees instalar:"
    echo
    i=1
    for c in "${COMPONENTS[@]}"; do
      mark=" "; [[ ${SEL[$c]:-0} == 1 ]] && mark="${C_OK}x${C_RST}"
      printf '   %2d) [%s] %s\n' "$i" "$mark" "$(label "$c")"
      ((i++))
    done
    echo
    echo "    a) Marcar todo    n) Desmarcar todo    Enter) Guardar y volver"
    read -rp "  > " ans
    case $ans in
      "") save_selection; sleep 1; return ;;
      a)  select_all ;;
      n)  SEL=() ;;
      *)
        if [[ $ans =~ ^[0-9]+$ ]] && ((ans >= 1 && ans <= ${#COMPONENTS[@]})); then
          c="${COMPONENTS[$((ans - 1))]}"
          if [[ ${SEL[$c]:-0} == 1 ]]; then SEL["$c"]=0; else SEL["$c"]=1; fi
        fi
        ;;
    esac
  done
}

# ── Instaladores ─────────────────────────────────────────────────────────────
install_shell() {
  info "DarkShadowShell"
  if ! command -v git >/dev/null 2>&1; then
    run sudo pacman -S --needed --noconfirm git base-devel || return 1
  fi
  if [[ -d $SHELL_DIR/.git ]]; then
    run git -C "$SHELL_DIR" pull --ff-only || return 1
  else
    run git clone "$SHELL_REPO" "$SHELL_DIR" || return 1
  fi
  # Se ejecuta SU instalador tal cual, desde su carpeta.
  run env -C "$SHELL_DIR" bash ./install.sh "${SHELL_ARGS[@]}"
}

aur_helper() {
  if   command -v yay  >/dev/null 2>&1; then echo yay
  elif command -v paru >/dev/null 2>&1; then echo paru
  elif ((DRY_RUN)); then echo yay    # solo para mostrar el comando en dry-run
  fi
}

# DarkShadowShell y varios programas necesitan yay: si no está, lo instala.
ensure_yay() {
  command -v yay >/dev/null 2>&1 && return 0
  info "yay no está instalado: lo instalo"
  run sudo pacman -S --needed --noconfirm git base-devel || return 1

  # En CachyOS suele estar en los repos; si no, se compila desde el AUR.
  if ((DRY_RUN)) || pacman -Si yay >/dev/null 2>&1; then
    run sudo pacman -S --needed --noconfirm yay && return 0
    warn "Falló pacman con yay; lo compilo desde el AUR"
  fi

  local tmp
  tmp=$(mktemp -d)
  run git clone https://aur.archlinux.org/yay-bin.git "$tmp/yay-bin" || return 1
  run env -C "$tmp/yay-bin" makepkg -si --noconfirm || return 1
  rm -rf "$tmp"
}

# Instala un programa de PKG_TABLE: repos oficiales → AUR → Flatpak.
install_pkg() {
  local id=$1
  local name=${PKG_NAME[$id]} repo=${PKG_REPO[$id]} aur=${PKG_AUR[$id]} fp=${PKG_FLATPAK[$id]}
  local helper
  info "$name"

  if [[ -n $repo ]] && { ((DRY_RUN)) || pacman -Si "$repo" >/dev/null 2>&1; }; then
    run sudo pacman -S --needed --noconfirm "$repo" && return 0
    warn "Falló pacman con $repo; pruebo otra vía"
  fi

  helper=$(aur_helper)
  if [[ -n $aur && -n $helper ]]; then
    run "$helper" -S --needed --noconfirm "$aur" && return 0
    warn "Falló $helper con $aur; pruebo otra vía"
  fi

  if [[ -n $fp ]] && command -v flatpak >/dev/null 2>&1; then
    warn "$name: uso Flatpak (la shell puede no integrarse igual con esta versión)"
    run flatpak install -y flathub "$fp" && return 0
  fi

  err "No he podido instalar $name (¿falta paru/yay o flatpak?)"
  return 1
}

# Copia el contenido de $1 dentro de $2 (mezcla, no borra lo que ya hay).
# Si un archivo ya existía y es distinto, se guarda antes en $BACKUP_DIR/$3/.
deploy_tree() {
  local src=$1 dst=$2 name=$3 f rel target
  if [[ ! -d $src ]]; then err "No existe $src"; return 1; fi
  info "Dotfiles → $dst"
  while IFS= read -r -d '' f; do
    rel="${f#"$src"/}"
    target="$dst/$rel"
    if [[ -e $target && ! -L $target ]] && ! cmp -s "$f" "$target"; then
      run mkdir -p "$BACKUP_DIR/$name/$(dirname "$rel")"
      run cp -a "$target" "$BACKUP_DIR/$name/$rel"
    fi
    run mkdir -p "$(dirname "$target")"
    run cp -a "$f" "$target"
  done < <(find "$src" -type f -print0)
}

# ── Ejecución ────────────────────────────────────────────────────────────────
run_install() {
  FAILED=()
  local c name need_yay=0
  for c in "${COMPONENTS[@]}"; do
    [[ ${SEL[$c]:-0} == 1 ]] || continue
    [[ $c == shell || -n ${PKG_NAME[$c]:-} ]] && need_yay=1
  done
  if ((need_yay)); then
    echo
    ensure_yay || warn "No he podido instalar yay; la shell y los programas del AUR pueden fallar"
  fi

  for c in "${COMPONENTS[@]}"; do   # orden canónico
    [[ ${SEL[$c]:-0} == 1 ]] || continue
    echo
    case $c in
      shell)       install_shell || FAILED+=("$c") ;;
      home)        deploy_tree "$HOME_SRC" "$HOME" home || FAILED+=("$c") ;;
      dots:*)
        name="${c#dots:}"
        deploy_tree "$DOTS_DIR/$name" "$HOME/.config/$name" "$name" || FAILED+=("$c")
        ;;
      *)           install_pkg "$c" || FAILED+=("$c") ;;
    esac
  done

  echo
  if ((${#FAILED[@]})); then
    warn "Terminado con fallos en: ${FAILED[*]}"
  else
    info "Todo instalado."
  fi
  [[ -d $BACKUP_DIR ]] && info "Backup de lo sustituido: $BACKUP_DIR"
  echo "  Cierra sesión y entra en Niri para ver todos los cambios."
}

confirm() {
  local r
  read -rp "  ¿Continuar? [S/n] " r
  [[ ${r,,} != n ]]
}

# ── 2) Install all / 3) Custom install ───────────────────────────────────────
do_install_all() {
  select_all
  banner
  echo "  ${C_BOLD}Install all${C_RST} — se instalará:"
  local c; for c in "${COMPONENTS[@]}"; do echo "   • $(label "$c")"; done
  echo
  confirm || return 0
  run_install
}

do_install_custom() {
  load_selection
  if (( $(count_selected) == 0 )); then
    warn "Aún no has elegido nada (o selection.conf no existe). Abro Config."
    sleep 1
    config_menu
    load_selection
    (( $(count_selected) == 0 )) && { warn "Nada seleccionado."; return 0; }
  fi
  banner
  echo "  ${C_BOLD}Custom install${C_RST} — se instalará:"
  local c
  for c in "${COMPONENTS[@]}"; do
    [[ ${SEL[$c]:-0} == 1 ]] && echo "   • $(label "$c")"
  done
  echo
  confirm || return 0
  run_install
}

# ── Menú principal ───────────────────────────────────────────────────────────
main_menu() {
  local ans
  while true; do
    banner
    echo "   1) Config          elige qué quieres instalar"
    echo "   2) Install all     instala todo tal cual"
    echo "   3) Custom install  instala lo que marcaste en Config"
    echo "   q) Salir"
    echo
    read -rp "  > " ans
    case $ans in
      1) config_menu ;;
      2) do_install_all;    read -rp "  Enter para volver al menú..." _ ;;
      3) do_install_custom; read -rp "  Enter para volver al menú..." _ ;;
      q|Q) exit 0 ;;
    esac
  done
}

# ── Main ─────────────────────────────────────────────────────────────────────
main() {
  local arg
  for arg in "$@"; do
    case $arg in
      --dry-run) DRY_RUN=1 ;;
      --all)     MODE=all ;;
      --custom)  MODE=custom ;;
      -h|--help) sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
      *) err "Opción desconocida: $arg"; exit 1 ;;
    esac
  done

  if ((EUID == 0)); then
    err "No lo ejecutes como root (usa tu usuario; pedirá sudo cuando haga falta)."
    exit 1
  fi
  [[ -f /etc/arch-release ]] || warn "Esto no parece Arch/CachyOS; el script usa pacman/AUR."

  discover_components

  case $MODE in
    all)    do_install_all ;;
    custom) do_install_custom ;;
    menu)   main_menu ;;
  esac
}

main "$@"
