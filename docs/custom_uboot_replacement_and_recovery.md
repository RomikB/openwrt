# Кастомный U-Boot и разметка 0:MIBIB (Xiaomi Router BE3600 RD15 / RD16)

> **Статус**: Актуальная техническая спецификация ветки `openwrt-25-uboot` (`uboot-ipq53xx-be3600`, `PKG_RELEASE:=1`)  
> **Целевая платформа**: Qualcomm IPQ5332 (4x Cortex-A7 @ 1.1 GHz), Xiaomi Router BE3600 (RD15 / RD16)  
> **Подсистемы**: SBL1, BootConfig, U-Boot 2016 (`0:APPSBL`), свитч Motorcomm YT9215S, 2.5G PHY (QCA8081 / YT8821), SPI-NAND (W25N01KWZEIG / UM19A0LISW), `0:MIBIB`, `bdata`  
> **Пользовательская инструкция по установке**: [uboot_install_guide.md](uboot_install_guide.md)

---

## 1. Назначение и аппаратный профиль

### 1.1. Зачем нужен кастомный U-Boot
На стоковой разметке Xiaomi флеш-память 128 MiB разделена на два слота по 42 MiB (`rootfs` и `rootfs_1`), `crash` (0.5 MiB) и `overlay` (26.75 MiB). При переходе на расширенную разметку OpenWrt ([`vendor_scripts/rd15_mibib_full.conf`](../vendor_scripts/rd15_mibib_full.conf)) объём `rootfs` увеличивается до **111.25 MiB** за счёт объединения `rootfs_1`, `crash` и `overlay` и переноса `bdata` в конец флеша.

Кастомный U-Boot с Webfailsafe (`http://192.168.1.1`) решает задачи, невозможные на стоковом загрузчике:
* Аварийное восстановление по сети (HTTPD + встроенный DHCP-сервер + Web Terminal) на всех LAN/WAN-портах при удержании **Reset**.
* Валидируемая поблочная перезапись `0:MIBIB` с автоматической миграцией `bdata` до модификации таблицы разделов.
* Прямая прошивка OpenWrt (`.ubi`), U-Boot (`.mbn` в `0:APPSBL`) и `bdata` (с проверкой IEEE CRC32) без UART/TFTP.
* Совместимость со стоковой прошивкой Xiaomi и OpenWrt (64 KiB `0:APPSBLENV`, dual-boot флаги `flag_dual_rootfs` / `flag_boot_rootfs`, автосинхронизация `bootargs` / `fsbootargs`).

### 1.2. Аппаратный профиль платформы
* **SoC**: Qualcomm IPQ5332 (ARMv7 Cortex-A7).
* **Варианты плат**:
  * **RD15**: порт 2.5G (`port@0`, `uniphy_id = 0`) на внешнем трансивере **QCA8081** (MDIO `12`, PHY ID `0x004d`) или **Motorcomm YT8821** (MDIO `7`, PHY ID `0x4f51`); гигабитные порты LAN 1–3 и WAN через свитч **Motorcomm YT9215S** (`port@1`, `uniphy_id = 1`, 2500Base-X).
  * **RD16**: внешний 2.5G PHY отсутствует (`UNUSED_PHY_TYPE`); все порты обслуживаются свитчем YT9215S.
* **SPI-NAND (128 MiB, 1024 блока по 128 KiB, страница 2048 Б)**:
  * **Winbond W25N01KWZEIG**: JEDEC ID `0xef 0xbe 0x21`, логика **1.8V** (корпус WSON-8).
  * **UM19A0LISW**: JEDEC ID `0xb0 0x15` (поддержка добавлена патчем `003`).
* **Криптографический статус загрузчиков (аудит дампов RD15)**:
  * `0:SBL1` и `0:QSEE` (TrustZone) подписаны OEM-ключами (цепочка из 3 сертификатов X.509 + RSASSA-PSS SHA-256).
  * `0:APPSBL` / `0:APPSBL_1` (U-Boot) **не имеет цифровой подписи** (`cert_chain_size = 0`, `sig_ptr = 0`): SBL1 проверяет только валидность заголовка ELF (`\x7fELF`), метаданные MBN v6 (`Image ID = 21`) и SHA-256 хеши сегментов.

---

## 2. Архитектура пакета OpenWrt и сборка

Пакет расположен в [`package/boot/uboot-ipq53xx-be3600/`](../package/boot/uboot-ipq53xx-be3600/):

| Файл | Назначение |
| :--- | :--- |
| [`Makefile`](../package/boot/uboot-ipq53xx-be3600/Makefile) | `PKG_RELEASE:=1`, источник [`RomikB/u-boot-2016`](https://github.com/RomikB/u-boot-2016.git) (`PKG_SOURCE_VERSION:=1f0979a2f6871eeb93e191e1dc9052a222b83919`), `PKG_TARGETS:=bin`, `PKG_FLAGS:=nonshared`, `DEFAULT:=y if TARGET_ipq53xx_ipq53xx_32` |
| [`files/ipq5332_be3600_defconfig`](../package/boot/uboot-ipq53xx-be3600/files/ipq5332_be3600_defconfig) | Конфигурация сборки (`CONFIG_IPQ5332_XIAOMI_BE306=y`, `CONFIG_QCA8081_PHY=y`, `CONFIG_YT8821_PHY=y`, `CONFIG_QPIC_SERIAL=y`, `CONFIG_UBI_WRITE=y`, Webfailsafe + DHCPD) |
| [`files/elftombn.py`](../package/boot/uboot-ipq53xx-be3600/files/elftombn.py) | Упаковка ELF `u-boot` в контейнер MBN v6 с SHA-256 хешами сегментов для SBL1 |
| [`patches/001`–`012`](../package/boot/uboot-ipq53xx-be3600/patches/) | Набор платформенных патчей (описан в разделе 3) |

### Требования и команды сборки
1. Загрузчик компилируется **строго выделенным тулчейном ядра GCC 7.5.0** (`KERNEL_CC`, предварительно собирается через `./vendor_scripts/build_kmod_toolchain.sh`) и использует host `dtc` из дерева Linux (`make target/linux/compile`).
2. Сборка пакета:
   ```sh
   make package/boot/uboot-ipq53xx-be3600/clean package/boot/uboot-ipq53xx-be3600/compile V=s
   ```
   *(Если `.config` не синхронизирован после добавления `DEFAULT:=y`, обновите конфиг через `make defconfig` или передайте `CONFIG_PACKAGE_uboot-ipq53xx-be3600=y` в параметрах `make`.)*
3. Артефакты сборки в `bin/targets/ipq53xx/ipq53xx_32/`:
   * `openwrt-ipq53xx-xiaomi_rd15-u-boot.mbn` — образ U-Boot для прошивки в `0:APPSBL`.
   * `openwrt-ipq53xx-xiaomi_rd15-mibib-full.mibib` — полная таблица разделов из [`vendor_scripts/rd15_mibib_full.conf`](../vendor_scripts/rd15_mibib_full.conf).

---

## 3. Патчи (`001`–`012`) и внутреннее устройство

### 3.1. Сеть, свитч YT9215S, 2.5G PHY и Webfailsafe (`001`, `004`, `005`, `007`)

* **[`001-board-rd15-yt9215s-switch-and-phy-init.patch`](../package/boot/uboot-ipq53xx-be3600/patches/001-board-rd15-yt9215s-switch-and-phy-init.patch)**:
  * **DTS (`arch/arm/dts/ipq5332-xiaomi-be306.dts`)**:
    * Алиас `reset_key = "/tlmm-gpio/key_gpio/reset"` для входа в Webfailsafe без зависимости от `0:APPSBLENV`.
    * `port@0` (`uniphy_id = 0`, `PORT_WRAPPER_SGMII_PLUS`): внешний 2.5G PHY (значение `phy_address`/`phy_type` обновляется динамически).
    * `port@1` (`uniphy_id = 1`, `PORT_WRAPPER_SGMII_PLUS`, `phy_type = UNUSED_PHY_TYPE`, `forced-speed = <2500>`, `forced-duplex = <1>`): аплинк свитча YT9215S (Port 8).
  * **Последовательность в `board_eth_init()` (`board/qca/arm/ipq5332/ipq5332.c`)**:
    1. `ipq5332_eth_initialize()` — снятие сброса GPIO и инициализация MDIO.
    2. `mdelay(100)` + `board_detect_2p5g_phy()` — опрос MDIO `12` (`0x004d` → QCA8081) и MDIO `7` (`0x4f51` → YT8821) с записью результата в FDT `/ess-switch/port_phyinfo/port@0` (при отсутствии — `UNUSED_PHY_TYPE` для RD16).
    3. `ipq5332_edma_init(NULL)` — поднятие EDMA и калибровка UNIPHY0/UNIPHY1.
    4. `mdelay(60)` + `ipq_set_mdio_mode(0, 0)` + `board_yt9215s_init()` — настройка свитча YT9215S через стоковый SMI-протокол на адресе `0x1D` (запись в Reg `0`/`2`, чтение через Reg `1`/`3`):
       * Port 8 (`CPU Uplink`, `2500Base-X` Force Link): `0x80028 = 0x1`, `0x80394 = 0x0`, `0x8008c = 0x27a`, `0x80120 = 0x1fc`.
       * Медные порты `0..4`: `0x80100 + 4*i = 0x278` (TX/RX MAC + автосинхронизация скорости PHY).

* **[`004-edma-fix-txmac-and-recv.patch`](../package/boot/uboot-ipq53xx-be3600/patches/004-edma-fix-txmac-and-recv.patch)** (`drivers/net/ipq5332/ipq5332_edma.c`):
  * Проброс реального числа принятых кадров `cleaned_count` через `ipq5332_edma_clean_rx()` → `ipq5332_edma_rx_complete()` → `ipq5332_eth_recv()`.
  * Исправление индекса в `ppe_port_bridge_txmac_set(i, 1)`.
  * Обработка fixed-link свитча на `i == 1` (`phy_type == UNUSED_PHY_TYPE`): при смене скорости или сброшенном бите `TE` в `XGMAC1` сбрасывает и настраивает `XGMAC1` на `2500M` (`0x4`, клоки `{0x301, 0, 0x401, 0}`), **затем** ожидает синхронизацию PCS `phy_status_get_from_ppe(1) == 0` (до 200 мс), фиксирует `old_speed[1] = FAL_SPEED_2500` и включает TX MAC `ppe_port_bridge_txmac_set(1, 0)`.
  * Для активного PHY-порта (`status == 0`) в ветке `old_speed[i] == curr_speed[i]` дополнительно проверяет бит `TE` в `XGMAC` и гарантирует `ppe_port_bridge_txmac_set(i, 0)`.

* **[`005-failsafe-httpd-dhcp-poll-and-flash-protect.patch`](../package/boot/uboot-ipq53xx-be3600/patches/005-failsafe-httpd-dhcp-poll-and-flash-protect.patch)**:
  * `failsafe/failsafe_httpd.c`: отключает `flash_backup` (`webfailsafe_backup_avail_enabled = 0`), делает безусловным вызов `dhcpd_poll_server()` после `eth_rx()` и отправляет `ppe_arp_kickstart()` каждые 2 секунды (и при подъёме линка).
  * `net/httpd.c`:
    * при обновлении U-Boot через Webfailsafe пишет **только** в `0:APPSBL` (`0:APPSBL_1` не перезаписывается);
    * при прошивке Firmware по умолчанию шьёт `rootfs`, а `rootfs_1` — только при `flag_dual_rootfs != "0"`, `flag_boot_rootfs != "0"` и наличии `rootfs_1` в таблице разделов (`getpart_offset_size("rootfs_1", ...) == 0`).
  * `lib/ipq_api.c`: платформенный `eth_check_link_change()` опрашивает медные порты `0..4` YT9215S (`yt9215s_reg_read(0x00080200 + 4*p) & BIT(9)`) и внешний 2.5G PHY (MDIO `12` и `7`), инициируя `eth_init()` и ARP-анонс с холодного старта на любом порту 1–4.

* **[`007-webfailsafe-english-ui.patch`](../package/boot/uboot-ipq53xx-be3600/patches/007-webfailsafe-english-ui.patch)**: перевод веб-интерфейса Webfailsafe (`failsafe/html/pig/*`) на английский язык.

### 3.2. Окружение, Dual-Boot, SPI-NAND, cmdline и LED (`002`, `003`, `006`, `008`, `012`)

* **[`002-board-rd15-env-ethprime-reset.patch`](../package/boot/uboot-ipq53xx-be3600/patches/002-board-rd15-env-ethprime-reset.patch)**: задаёт `CONFIG_BOOTARGS="console=ttyMSM0,115200n8 earlycon keep_bootcon"` и `CONFIG_EXTRA_ENV_SETTINGS` (`reset_key=43`, `ethprime=eth0`, `bootcmd=bootipq`). *(Ключи `clk_ignore_unused vmalloc=1G` добавляет сам Linux DTB через `bootargs-append`.)*
* **[`003-qpic-nand-add-um19a0lisw.patch`](../package/boot/uboot-ipq53xx-be3600/patches/003-qpic-nand-add-um19a0lisw.patch)**: добавляет `UM19A0LISW` (`0xb0, 0x15`) в таблицу `qpic_serial_nand_tbl[]` (`drivers/mtd/nand/qpic_nand.c`). Поддержка `W25N01KWZEIG` (`0xef, 0xbe, 0x21`) уже включена в форк `u-boot-2016`.
* **[`008-env-size-64k-stock-compat.patch`](../package/boot/uboot-ipq53xx-be3600/patches/008-env-size-64k-stock-compat.patch)**: уменьшает `CONFIG_ENV_SIZE_MAX` с 256 KiB до **64 KiB** (`0x10000`) для полной бинарной совместимости CRC32 с заводским `0:APPSBLENV` и `/etc/fw_env.config` в OpenWrt.
* **[`006-bootqca-dual-boot-rootfs.patch`](../package/boot/uboot-ipq53xx-be3600/patches/006-bootqca-dual-boot-rootfs.patch)** (`board/qca/arm/common/board_init.c`, `cmd_bootqca.c`):
  * **Выбор слота**: по умолчанию всегда выбирается `rootfs`. Переключение на `rootfs_1` срабатывает только при `flag_dual_rootfs != "0"`, `flag_boot_rootfs != "0"` (или не задан) и реальном наличии раздела `rootfs_1` (`smem_getpart("rootfs_1", ...) == 0`).
  * **Синхронизация `bootargs` и `fsbootargs` в `0:APPSBLENV`**:
    * При загрузке `cmd_bootqca.c` (`update_bootargs()`) склеивает `<bootargs> + " " + <fsbootargs> + " rootwait"`.
    * В `set_fs_bootargs()` (до `update_bootargs()`) проверяется: если `fsbootargs` не совпадает с `ubi.mtd=<активный_слот> root=mtd:ubi_rootfs rootfstype=squashfs` или `bootargs` пуст / содержит устаревший `ubi.mtd=` или `root=mtd:`, переменные обновляются и **однократно** сохраняются в NAND через `saveenv()`. На последующих загрузках при валидном env записи во флеш не происходит. Переменные `flag_dual_rootfs` и `flag_boot_rootfs` не удаляются, что сохраняет совместимость со стоком.
* **[`012-board-rd15-restore-blue-led-pwm-mux.patch`](../package/boot/uboot-ipq53xx-be3600/patches/012-board-rd15-restore-blue-led-pwm-mux.patch)** (`board/qca/arm/common/fdt_fixup.c`): в `ft_board_setup()` под `#ifdef CONFIG_IPQ5332_XIAOMI_BE306` перед передачей управления ядру возвращает TLMM `GPIO30` (синий LED) из режима обычного GPIO (`func = 0`, выставляемого `led_init()` для Webfailsafe) в режим PWM (`func = 4`, `GPIO_NO_PULL`, `drvstr = 8 mA`, `oe = 0` → `0x000000D0`, побитово совпадает со стоковым U-Boot). Необходимо для совместимости со стоковой прошивкой MiWiFi, в DTB которой для `gpio30` ошибочно указано `function = "pwm2"` вместо `"pwm1"`, из-за чего `pinctrl` ядра пропускает настройку этого пина.

### 3.3. Безопасное обновление `0:MIBIB`, `bdata` и автомиграция (`009`, `010`, `011`)

* **[`009-httpd-redundant-mibib-write-with-validation.patch`](../package/boot/uboot-ipq53xx-be3600/patches/009-httpd-redundant-mibib-write-with-validation.patch)** (`lib/mibib_check.c`, `include/mibib_check.h`, `net/httpd.c`):
  * Валидация образа до стирания флеша (`mibib_validate_image()`), эквивалентная проверкам SBL1 (раздел 4).
  * Поблочная запись на NAND (`do_mibib_nand_upgrade()`): сначала копия с большим `age`, затем вторая копия, с контрольным чтением и побайтным сравнением каждой, после чего стираются неиспользуемые блоки `2..7`.
  * Фикс `do_mibib_reload_partition()`: выставляет `fileaddr = UPLOAD_ADDR` (`0x4B000000`) перед вызовом `mibib_reload`, чтобы последующие команды `flash` в той же сессии видели новую разметку.
* **[`010-webfailsafe-bdata-upgrade.patch`](../package/boot/uboot-ipq53xx-be3600/patches/010-webfailsafe-bdata-upgrade.patch)**: добавляет вкладку **BDATA** (`/bdata.html`, `accept: .bdata,.BDATA,bdata.*,BDATA.*`) со строгой проверкой little-endian IEEE 802.3 CRC32 по первым 64 KiB и read-back верификацией NAND.
* **[`011-mibib-auto-migrate-bdata.patch`](../package/boot/uboot-ipq53xx-be3600/patches/011-mibib-auto-migrate-bdata.patch)**: перед перезаписью `0:MIBIB` при смене смещения `bdata` автоматически переносит `bdata` на целевой адрес (подробности в разделе 4.3).

---

## 4. Подсистема `0:MIBIB` и миграция `bdata`

### 4.1. Как SBL1 читает и валидирует `0:MIBIB`
По статическому анализу `0:SBL1` (~`0x22200–0x2276c`):
1. SBL1 сканирует блоки NAND `0..63` подряд (на RD15 `0:MIBIB` занимает блоки `0x10..0x17`) в поисках до двух валидных копий, пропуская bad-блоки.
2. Копия (4 страницы по 2048 Б) валидна только если:
   * Страница 0: MBN magic `0xFE569FAC / 0xCD7F127A`, версия `4`, заголовок `age` по смещению `0x0C` (`!= 0xFFFFFFFF`).
   * Страница 1: sys-magic `0x55EE73AA / 0xE35EBDDB`, версия `4`, таблица разделов (1–32 записи по 28 байт).
   * Страница 2: usr-magic `0xAA7D1B9A / 0x1F7D48BC`, версия `4`.
   * Страница 3: footer-magic `0x9D41BEA1 / 0xF1DED2EA`, версия `1` и MSB-first CRC32 (полином `0x04C11DB7`, init `0`, без финального XOR) по страницам 0–2.
3. При двух валидных копиях SBL1 выбирает копию с **большим `age`**; если `age` равны или `0xFFFFFFFF` — загрузка прекращается с ошибкой.

Валидатор `mibib_validate_image()` в патче `009` проверяет все условия SBL1, плюс идентичность таблиц обеих копий, печатность и NUL-терминацию имён, непрерывность разделов без переполнения `u32`, наличие `0:SBL1` в блоке 0, `0:MIBIB` (минимум 2 блока в окне `0..63`) и суммарный размер в пределах ёмкости флеша (`nand_info[].size`).

### 4.2. Генератор `mibib_gen.py` и поддерживаемые разметки RD15

Инструмент [`vendor_scripts/mibib_gen.py`](../vendor_scripts/mibib_gen.py) генерирует и проверяет бинарные образы `0:MIBIB` (по умолчанию копия 0 с `age=0` и копия 1 с `age=1`):
```sh
python3 vendor_scripts/mibib_gen.py -i vendor_scripts/rd15_mibib_full.conf -o out.mibib
python3 vendor_scripts/mibib_gen.py --verify out.mibib
```

Сравнение двух актуальных конфигураций (геометрия 1024 блока × 128 KiB = 128 MiB):

| Раздел | Стоковая [`rd15_mibib.conf`](../vendor_scripts/rd15_mibib.conf) (24 раздела) | Полная [`rd15_mibib_full.conf`](../vendor_scripts/rd15_mibib_full.conf) (21 раздел) |
| :--- | :--- | :--- |
| `0:SBL1` .. `0:LICENSE` (ID 0–18) | Блоки `0x0000..0x0081` (`0:APPSBL` = `0x00B80000`, `0:APPSBL_1` = `0x00C80000`) | Идентичны (`0x0000..0x0081`) |
| `rootfs` (ID 19) | Старт `0x0082` (`0x1040000`), `0x150` блоков (**42.00 MiB**) | Старт `0x0082` (`0x1040000`), `0x37a` блоков (**111.25 MiB**, `0x6f40000`) |
| `rootfs_1` | Старт `0x01d2` (`0x3a40000`), `0x150` блоков (**42.00 MiB**) | Удалён (объединён в `rootfs`) |
| `bdata` | Старт `0x0322` (`0x6440000`), `0x004` блоков (`0x80000`, 0.50 MiB) | Старт `0x03fc` (`0x7f80000`), `0x004` блоков (`0x80000`, 0.50 MiB) |
| `crash` | Старт `0x0326` (`0x64c0000`), `0x004` блоков (0.50 MiB) | Удалён |
| `overlay` | Старт `0x032a` (`0x6540000`), `0x0d6` блоков (26.75 MiB) | Удалён |

### 4.3. Поблочная запись `0:MIBIB` и автоматическая миграция `bdata`

При обновлении таблицы разделов через Webfailsafe (`Partition Table`):
1. **До** любого стирания `0:MIBIB` вызывается `mibib_migrate_bdata()` (патч `011`):
   * Если смещение `bdata` не меняется (`old_off == new_off`) — ничего не делает.
   * Требует, чтобы в новой таблице присутствовал `bdata` размером `>= 64 KiB` и старый/новый диапазоны **не пересекались** (`0x6440000+0x80000` vs `0x7f80000+0x80000`).
   * Читает `bdata` со старого адреса, проверяет IEEE CRC32, записывает на новый адрес и проверяет read-back сравнением (если старый `bdata` уже повреждён, допускает продолжение только если на целевом адресе уже лежит валидный `bdata`). При любой ошибке отменяет прошивку `0:MIBIB` целиком — старые `0:MIBIB` и `bdata` остаются нетронутыми.
   * Работает симметрично: как при переходе со стока на `rd15_mibib_full.conf`, так и при откате обратно на стоковый `0:MIBIB`.
2. После успешной миграции `bdata` выполняется безопасная запись `0:MIBIB` (копия 1 с `age=1` → копия 0 с `age=0`):

| Этап записи | Блок 0 (`age=0`) | Блок 1 (`age=1`) | Что загрузит SBL1 при сбое питания |
| :--- | :--- | :--- | :--- |
| До старта | Старая | Старая | Старая таблица |
| Стирание/запись блока 1 | Старая | Битая (не проходит CRC) | Старая (блок 0) |
| Блок 1 записан и проверен | Старая (`age=0`) | Новая (`age=1`) | Новая (блок 1) |
| Стирание/запись блока 0 | Битая | Новая (`age=1`) | Новая (блок 1) |
| Готово (блоки 2–7 стёрты) | Новая (`age=0`) | Новая (`age=1`) | Новая (блок 1) |

---

## 5. `0:BOOTCONFIG`, аппаратные ограничения и восстановление (Unbrick)

### 5.1. Симметрия слотов `0:APPSBL` и ограничения SBL1
Раздел `0:BOOTCONFIG` (`mtd3`, адрес `0x00180000`) содержит 6 записей по 20 байт без CRC32 (SBL1 проверяет только `magic_start = 0xa3a2a1a0` и `magic_end = 0xb3b2b1b0`). Флаг `0:APPSBL primaryboot` расположен по смещению **`0x44` (68 байт)** — физический адрес на флешке **`0x00180044`**:
* `0` → загрузка из `0:APPSBL` (`mtd14`, `0x00B80000`, 1 MiB);
* `1` → загрузка из `0:APPSBL_1` (`mtd15`, `0x00C80000`, 1 MiB).

**Важно о поведении SBL1:**
* Драйвер SPI-NAND в SBL1 собран в режиме **Read-Only** (`nand_write`/`nand_erase` отсутствуют) — SBL1 не модифицирует `0:BOOTCONFIG` и не делает автооткат при зависании U-Boot или ошибке формата (`Error code 1000034 at boot_config.c Line 1130` при записи сырого `.bin` вместо `.mbn`).
* Слоты `0:APPSBL` и `0:APPSBL_1` аппаратно симметричны. Нельзя перезаписывать оба слота одновременно: сохранение нетронутого рабочего загрузчика в `0:APPSBL_1` позволяет восстановить роутер на программаторе правкой одного байта в `0:BOOTCONFIG` (`0x00180044`).

### 5.2. Блокировка RAM Boot (`go`) и критические правила
* **RAM Boot (`go <addr>`) на IPQ5332 аппаратно заблокирован**: TrustZone (`0:QSEE`) и контроллер XPU помечают буферы DDR битом **XN (Execute-Never)**, вызывая *Prefetch Abort* при попытке исполнения кода из загруженного буфера. Тестирование U-Boot возможно только записью во флеш.
* **Правило 1**: в `0:APPSBL` / `0:APPSBL_1` прошивать **строго `.mbn`** (`ELF 32-bit LSB ... ARM`), никогда не `.bin`.
* **Правило 2**: в OpenWrt всегда указывать устройство `/dev/mtd14`, а не имя `"0:APPSBL"` (двоеточие `:` в `mtd` считается разделителем).
* **Правило 3**: никогда не перезаписывать резервный `0:APPSBL_1` (`/dev/mtd15`) непроверенным образом.

### 5.3. Подключение UART (`J1`, 1.8V TTL)
Разъём `J1` (GPIO18 RX / GPIO19 TX, `115200 8N1`) работает с логическим уровнем **1.8V TTL**:
```text
┌─────────────────────────┐
│  [1]   [2]   [3]   [4]  │  (Площадка J1)
│  VCC   GND   TX    RX   │
└─────────────────────────┘
```
* **VCC (пин 1)**: **НЕ подключать**.
* **GND (пин 2)** → **GND** USB-UART адаптера.
* **TX роутера (пин 3)** → **RX** адаптера (напрямую, 1.8V безопасно).
* **TX адаптера (3.3V)** → **RX роутера (пин 4)** **строго через резистивный делитель** (например, 1 кОм + 1 кОм ≈ 1.65V).

### 5.4. Аварийное восстановление программатором (CH341A + 1.8V адаптер)
> [!CAUTION]
> Микросхема **Winbond W25N01KWZEIG** питается от **1.8V**! Использование CH341A без адаптера 1.8V выведет чип из строя.

Распиновка Winbond W25N01KW (WSON-8, вид сверху): `Pin 1 = /CS`, `Pin 2 = DO`, `Pin 3 = /WP`, `Pin 4 = GND`, `Pin 5 = DI`, `Pin 6 = CLK`, `Pin 7 = /HOLD`, `Pin 8 = VCC (1.8V)`.

После снятия полного дампа (`sudo ./snander -r full_dump_backup.bin`):
* **Быстрый способ (если `0:APPSBL_1` цел)**: считать `0:BOOTCONFIG` (`-a 0x00180000 -l 0x00020000`), изменить байт по смещению `68` (`0x44`) с `0x00` на `0x01`, стереть и записать блок `0x00180000` обратно → SBL1 загрузит резервный слот `0:APPSBL_1`.
* **Прямая запись в слот A (`0:APPSBL`, `0x00B80000`, 1 MiB)**:
  ```sh
  sudo ./snander -e -a 0x00B80000 -l 0x00100000
  sudo ./snander -w bin/targets/ipq53xx/ipq53xx_32/openwrt-ipq53xx-xiaomi_rd15-u-boot.mbn -a 0x00B80000
  ```

---

## 6. Известные ограничения и задачи для продолжения разработки

1. **Поддержка RD16**: автодетект `UNUSED_PHY_TYPE` в `board_detect_2p5g_phy()` и отключение 2.5G PHY уже реализованы, но отдельный конфиг MIBIB для RD16 (если разметка отличается от RD15) и стендовый тест U-Boot на физической плате RD16 ещё не проводились.
2. **Лимит размера загрузки `ptable` в `failsafe_httpd.c`**: для legacy-поля `name="mibib"` лимит берётся через `get_mibib_size()`, а для актуальной вкладки **Partition Table** (`name="ptable"`) стоит `get_max_size = NULL`. Стоит подключить `get_mibib_size` (либо проверку верхней границы) к записи `name="ptable"`.
3. **Нагрузочный тест потери питания при записи `0:MIBIB`**: поблочная очерёдность copy 1 → copy 0 и валидация `bdata` проверены программно и на штатных прошивках, но аппаратный тест с принудительным обесточиванием в момент стирания блока 0/1 на тестовой плате с EDL/программатором остаётся открытым пунктом валидации.
