# Выбор профиля прошивки OpenWrt (Xiaomi BE3600 RD15 / RD16)

Все профили прошивки уже содержат необходимые модули ядра (`kmod-nft-tproxy`, `kmod-nft-socket`, `kmod-nft-nat`, `kmod-nft-queue`, `kmod-nft-fib`, `kmod-nf-conntrack-netlink`, `kmod-tcp-bbr`, `kmod-inet-diag`, `kmod-netlink-diag`, `kmod-tun`, `kmod-amneziawg`), а также `ip-full` и `ca-bundle`. Ставить `kmod-*` вручную из внешних репозиториев не нужно.

Ниже приведено сравнение профилей для выбора под вашу задачу (размеры указаны для RD15, `factory.ubi` / SquashFS).

---

## Доступные профили

| Профиль | Размер (UBI / SquashFS) | Что встроено поверх базы | Для чего подходит |
| :--- | :---: | :--- | :--- |
| `xiaomi-rd15` / `xiaomi-rd16` | 19 MiB / 15 MiB | Только база и все нужные `kmod-*` | Стандартная и расширенная разметка: чистая система, если VPN/обход на базе `sing-box` не нужны |
| `xiaomi-rd15-singbox-ready` / `xiaomi-rd16-singbox-ready` | 22 MiB / 18 MiB | `ca-bundle`, `coreutils-base64`, `bind-dig`, `jq`, `curl`, `amneziawg-tools`, `luci-proto-amneziawg`, `zapret2`, `luci-app-zapret2` *(без Go/Rust-ядра)* | **На стандартной разметке** — только если вам нужны перечисленные модули без `sing-box`. **На расширенной разметке (`111 MiB`)** — для самостоятельной установки любого ядра (`tachyon-core`, `sing-box-extended` и др.) |
| `xiaomi-rd15-podkop` / `xiaomi-rd16-podkop` | 28 MiB / 24 MiB | Всё из `singbox-ready` + ядро **`podkop-engine`** | Готовая база под **Podkop** на стандартной и расширенной разметке (самый компактный Go-движок, оптимизации против ТСПУ, AmneziaWG через интерфейс `awg0`) |
| `xiaomi-rd15-forkop` / `xiaomi-rd16-forkop` | 31 MiB / 26 MiB | Всё из `singbox-ready` + ядро **`sing-box-forkop` (`base`)** | Готовая база под **Forkop** на стандартной и расширенной разметке (встроенные AmneziaWG 2.0/3.x, Cloudflare WARP, OpenVPN, TrustTunnel, VMess, AnyTLS) |

---

## Какой профиль выбрать под конкретный пакет

| Что хотите использовать | Рекомендуемый профиль | Что доставить после прошивки |
| :--- | :--- | :--- |
| **Podkop** *(стандартная и расширенная разметка)* | `podkop` | `podkop`, `luci-app-podkop` *(+ при желании `luci-i18n-podkop-ru`)* |
| **Forkop** *(встроенный AmneziaWG / WARP / TrustTunnel / OpenVPN; стандартная и расширенная разметка)* | `forkop` | `forkop`, `luci-app-forkop` *(+ при желании `luci-i18n-forkop-ru`)* |
| **Tachyon** *(с Rust-ядром `tachyon-core`)* | `singbox-ready` *(только расширенная разметка)* | `tachyon-core` *(~6.1–7.1 MiB)* и управляющий пакет `tachyon` |
| **Другой форк `sing-box`** *(например, `sing-box-extended`, ~31 MiB)* | `singbox-ready` *(только расширенная разметка)* | Нужный пакет ядра и его UI |
| **AmneziaWG (интерфейс `awg0`) и/или Zapret2** *(без прокси-ядра)* | `singbox-ready` | Ничего доставлять не нужно — всё уже встроено |
| **Без VPN и обхода блокировок** | Базовый (`xiaomi-rd15` / `xiaomi-rd16`) | Ничего доставлять не нужно |

---

## Важные примечания

* **Стандартная разметка (`ubi0`, ~38 MiB)**: свободного места в overlay после прошивки **`singbox-ready`** недостаточно для установки какого-либо ядра `sing-box`. Если нужен VPN или обход на базе `sing-box` — сразу выбирайте профиль **`podkop`** или **`forkop`**. Если `sing-box` не нужен — используйте **базовый профиль** либо **`singbox-ready`** (ради `amneziawg-tools`, `zapret2`, `curl`, `jq`, `bind-dig`, `coreutils-base64`).
* **Расширенная разметка (`111 MiB`)**: позволяет свободно использовать **`singbox-ready`** и доустанавливать любое прокси-ядро в основной раздел.
* **Совместимость пакетов**: `podkop` и `forkop` не предназначены для одновременной работы — используйте только один стек на одном роутере.
* **Ядерный vs встроенный AmneziaWG**: в `podkop-engine` встроенного AmneziaWG нет (работает через ядерный интерфейс `awg0` из `kmod-amneziawg` и `amneziawg-tools`). В `sing-box-forkop` (`base`) AmneziaWG и WARP работают прямо внутри ядра.
* **Hardware Flow Offloading**: для корректной работы прозрачного прокси (TProxy), Zapret2 и аппаратного ускорения Qualcomm PPE не включайте программный `flow_offloading` в настройках межсетевого экрана.
