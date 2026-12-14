# Инструкции и архитектурные правила для AI-агентов (AGENTS.md)

Проект: Кастомная прошивка **OpenWrt 24 (24.10 / master)** для маршрутизатора **Xiaomi Router BE3600 (RD15)** на ядре **Linux 5.4.213 (Qualcomm QSDK 12.5)**.

---

## 1. Системный профиль и таргеты

* **SoC**: Qualcomm IPQ5332 (4x Cortex-A7 @ 1.1 GHz).
* **Сетевые интерфейсы**:
  * **RD15**: `eth0` (Uplink 1G к свитчу YT9215S: LAN 1–3, WAN), `eth1` (2.5G LAN 4 к трансиверу QCA8081 / YT8821).
  * **RD16**: `eth0` (Uplink 1G к свитчу YT9215S: все 4 порта LAN 1–3, LAN 4/Port 0 и WAN обслуживаются свитчем YT9215S; порт 2.5G отсутствует).
* **Свитч**: Motorcomm YT9215S (5-портовый GE свитч: LAN 1–3, WAN; на RD16 дополнительно задействован Port 0 как LAN 4).
* **Wi-Fi**: 2.4 GHz On-SoC IPQ5312 (`ath0`, HE40) + 5 GHz PCIe QCN6432 (`ath1`, HE160/EHT160). Раздельные калибровочные файлы BDF `bdwlan.b0060` изолированы по подплатформам.
* **Целевой сабтаргет**:
  * `target/linux/ipq53xx/ipq53xx_32/` — единый сабтаргет для Xiaomi Router BE3600 (RD15 и RD16) на базе архитектуры Qualcomm Cortex-A7 (IPQ5332).
* **Профили сборки (`target/linux/ipq53xx/image/ipq53xx_32.mk`)**:
  * **RD15** (DTS: `ipq5332-rd15`, пакет 2.5G PHY `kmod-yt-phy-driver`, прошивка `qca-firmware-vendor-rd15`, FIT `miwifirom = 1.0.87`):
    * `xiaomi-rd15` — чистый релизный профиль. **Основной релизный профиль**.
    * `xiaomi-rd15-singbox` — профиль со встроенным sing-box, полным стеком модулей ядра для Podkop/Forkop (TPROXY, socket, NAT, BBR, inet/netlink-diag, TUN), Zapret2 и AmneziaWG.
    * `xiaomi-rd15-dev` — профиль разработчика (открытый WAN-доступ SSH/HTTP/HTTPS/iperf3, утилиты `iperf3`, `htop`, `tcpdump`, пакет `rd15-dev-mode`, тестовый стенд стокового Wi-Fi `wifi-stock-test`).
  * **RD16** (DTS: `ipq5332-rd16`, без `kmod-yt-phy-driver`, прошивка `qca-firmware-vendor-rd16`, FIT `miwifirom = 1.0.34`):
    * `xiaomi-rd16` — чистый релизный профиль.
    * `xiaomi-rd16-singbox` — профиль со встроенным sing-box и стеком обхода блокировок.

---

## 2. Жесткие ограничения (Critical Invariants) — НЕ НАРУШАТЬ!

### 2.1. Лимиты флеш-памяти (Бюджет UBI)
* **`ubi0` (~38 МБ суммарно)**: Содержит SquashFS ROM + оверлей `rootfs_data`.
  * **СТРОГО ЗАПРЕЩЕНО** добавлять тяжелые пакеты (`python`, `samba4`, `transmission`, debug symbols, `valgrind`) в `DEFAULT_PACKAGES` в `target.mk`.
  * Размер сжатого SquashFS образа не должен превышать **24–26 МБ**, иначе у пользователя не останется места под сохранение настроек в overlay.
* **`ubi1` (~20 МБ)**: Монтируется в `/data` и используется для опциональных пакетов пользователя (`opkg -d data`).
* **Полная разметка с кастомным U-Boot (`vendor_scripts/rd15_mibib_full.conf`)**: При установке `uboot-ipq53xx-be3600` и полной таблицы разделов `0:MIBIB` слот `rootfs` расширяется до **111.25 МБ** (за счёт объединения `rootfs_1`, `crash` и `overlay` с переносом `bdata` в конец флеша `0x3fc..0x3ff`). При этом лимит SquashFS **24–26 МБ** сохраняется обязательным для совместимости со стоковой разметкой.

### 2.2. Правило двух компиляторов и вермаджик (Vermagic)
* Стоковый вермаджик: **`5.4.213 SMP preempt mod_unload ARMv7 p2v8`**.
* Ядро и ВСЕ модули ядра (`kmod-*`) компилируются **строго выделенным тулчейном ядра GCC 7.5.0** (`vendor_toolchain/`, путь в staging: `staging_dir/toolchain-arm_cortex-a7+neon-vfpv4_gcc-7.5.0_kernel`).
* Пакеты пространства пользователя (userland) компилируются **штатным GCC 13.3.0** (OpenWrt).
* **СТРОГО ЗАПРЕЩЕНО** менять компилятор ядра на GCC 13 или модифицировать флаги вермаджика ядра.

### 2.3. Межсетевой экран и аппаратный оффлоад PPE
* В системе штатно используется **`firewall4`** (`nftables 1.1.x` + `ucode`).
* **СТРОГО ЗАПРЕЩЕНО** включать программный `flow_offloading='1'` или `flow_offloading_hw='1'` в `/etc/config/firewall`. Программный `flowtable` перехватывает пакеты на сетевом `ingress` до точки `POST_ROUTING`, лишая `ecm.ko` возможности передать сессии в аппаратный кремниевый акселератор Qualcomm PPE (2.5 Gbps Line Rate).

### 2.4. Изоляция библиотек вендора (`ld-vendor`)
* Закрытые вендорные демоны (`qca-hostapd`, `cnssdaemon`, `nvram-vendor`) работают через изолированный загрузчик `/lib/ld-vendor.so.1` и библиотеки с префиксом `v_l*.so` (`v_lc.so`, `v_lssl.so.1.1`).
* **ЗАПРЕЩЕНО** перелинковывать закрытые бинарники вендора напрямую с системным Musl libc или OpenSSL 3.x.

### 2.5. Регуляторный домен Wi-Fi (CN BDF)
* Заводские калибровки в `0:ART` привязаны к Китаю. В `/lib/wifi/hostapd_config.sh` и `mac80211.sh` задан `country_code=CN` и `ieee80211d=1` (стоковое поведение). Физический регуляторный домен радиомодулей (`wifi0`, `wifi1`) переключается через `cfg80211tool wifiX setCountry CN`, разблокируя каналы 12–13 и мощность до 33 dBm.

### 2.6. Языковые стандарты и стиль коммитов (Language & Commit Policy)
* Комментарии в исходном коде и описания коммитов Git (commit messages) пишутся исключительно на английском языке.
* Сообщения коммитов (commit messages) оформляются строго в стиле OpenWrt: префикс подсистемы/пакета (`<target/subtarget>:`, `<package>:`, `docs:`), краткое описание в повелительном наклонении (imperative mood, e.g. `add`, `fix`, `migrate`), без точки в конце первой строки.
* Основным языком документации является русский (но не единственным).

### 2.7. Скрипты инициализации Preinit
* **СТРОГО ЗАПРЕЩЕНО** использовать `exit 0` в скриптах каталога `/lib/preinit/`. Скрипты preinit подключаются через сорсинг (`. "$file"`), и прямой вызов `exit 0` немедленно завершает процесс PID 1, вызывая панику ядра и bootloop.
* Для досрочного завершения или безопасных заглушек использовать строго: `return 0 2>/dev/null || exit 0`.

### 2.8. Архитектура размещения файлов платформы (`base-files`)
* Все платформенные скрипты, сервисы и конфигурации маршрутизаторов RD15 и RD16 размещаются строго в оверлее сабтаргета `target/linux/ipq53xx/ipq53xx_32/base-files/`.
* Запрещено модифицировать ванильные системные файлы в апстримных пакетах (`package/base-files/`).

---

## 3. Сборочные команды и скрипты

| Задача | Команда |
| :--- | :--- |
| **Сборка тулчейна ядра GCC 7.5.0** | `./vendor_scripts/build_kmod_toolchain.sh` |
| **Генерация vendor_feed из стока** | `./vendor_scripts/prepare_feed.sh [rd15|rd16] [firmware.bin]` *(по умолчанию RD15)* |
| **Патчинг внешних фидов OpenWrt** | `./vendor_scripts/patch_feeds.py` |
| **Применение defconfig сабтаргета** | `./vendor_scripts/prepare_config.sh [rd15|rd16|all]` *(по умолчанию RD15)* |
| **Компиляция ядра и образов** | `make target/linux/compile -j$(nproc)` / `make -j$(nproc)` |
| **Сборка кастомного U-Boot и MIBIB** | `make package/boot/uboot-ipq53xx-be3600/compile V=s` |
| **Путь к собранным UBI, U-Boot и MIBIB** | `bin/targets/ipq53xx/ipq53xx_32/` |

---

## 4. Индекс-карта документации (Deep-Dive Links)

При выполнении специализированных задач обращайтесь к профильным документам в каталоге `docs/`:

* **Миграция на OpenWrt 25, переход netifd на Ucode, пакет wifi-scripts и адаптация preinit**:
  $\to$ [docs/openwrt25_wifi_and_network_migration.md](docs/openwrt25_wifi_and_network_migration.md)
* **Архитектура гибрида, Wi-Fi стек, системные патчи procd/netifd/busybox, BDF**:
  $\to$ [docs/architecture.md](docs/architecture.md)
* **Режимы Wi-Fi (AP, Multi-SSID Guest, STA/WISP), LuCI, матрица и статус**:
  $\to$ [docs/wifi_architecture_and_modes.md](docs/wifi_architecture_and_modes.md)
* **Трассировка команд вендорного драйвера QSDK (171 вызов cfg80211tool/wlanconfig/hostapd)**:
  $\to$ [docs/stock_wifi_driver_trace.md](docs/stock_wifi_driver_trace.md)
* **Коммутатор Motorcomm YT9215S, сетевой стек, ревизии 2.5G PHY (QCA8081 / YT8821), 4 патча драйвера, DSA**:
  $\to$ [docs/switch_yt9215s.md](docs/switch_yt9215s.md)
* **Кастомный U-Boot (Webfailsafe), патчи `001`–`012`, безопасная прошивка `0:MIBIB`, автомиграция `bdata` и восстановление (Unbrick)**:
  $\to$ [docs/custom_uboot_replacement_and_recovery.md](docs/custom_uboot_replacement_and_recovery.md)
* **Пользовательская инструкция по установке кастомного U-Boot, полной разметки `0:MIBIB` (111.25 MiB) и откату на сток**:
  $\to$ [docs/uboot_install_guide.md](docs/uboot_install_guide.md)
* **Архитектура QinQ (802.1ad) для пользовательских VLAN поверх открытого DSA (перспективная доработка)**:
  $\to$ [docs/dsa_qinq_architecture.md](docs/dsa_qinq_architecture.md)
* **Ядро QSDK 12.5, аудит 18 модулей PPE/ECM/SSDK/Switch, конвейер vendor_feed**:
  $\to$ [docs/kernel_and_vendor_feed.md](docs/kernel_and_vendor_feed.md)
* **Анализ различий QSDK 12.4 и 12.5, дефекты STA/Rate Control, необходимость отката и матрица тестов**:
  $\to$ [docs/qsdk12_4_vs_12_5_analysis_and_rollback.md](docs/qsdk12_4_vs_12_5_analysis_and_rollback.md)
* **Firewall4 (nftables), аппаратный оффлоад PPE/ECM, стенд и методика iperf3**:
  $\to$ [docs/networking_and_firewall.md](docs/networking_and_firewall.md)
* **Методика и результаты бенчмарков аппаратного ускорения (Qualcomm PPE/ECM, RAM baseline)**:
  $\to$ [docs/traffic_acceleration_benchmarks.md](docs/traffic_acceleration_benchmarks.md)
* **Безопасность, обход блокировок (Zapret2, RuAntiBlock), VPN (AmneziaWG) и DNS**:
  $\to$ [docs/security_and_bypasses.md](docs/security_and_bypasses.md)
* **Дорожная карта, бюджет флеш-памяти и активный бэклог (AmneziaWG, LuCI)**:
  $\to$ [docs/roadmap.md](docs/roadmap.md)
* **Архив исторических логов и завершенных отчетов**:
  $\to$ [docs/archive/](docs/archive/) (`dsa_implementation.md`, `stock_wifi_bridge_mlo_and_mesh_analysis.md`, `channel_12_13_regulatory.md`, `dmesg_analysis.md`, `amneziawg_kernel54.md`, `qsdk_audit_notes.md`, `migration_to_1081_kernel.md`)


