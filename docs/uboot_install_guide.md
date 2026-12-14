# Инструкция по установке кастомного U-Boot и полной разметки MIBIB (Xiaomi Router BE3600 RD15)

> [!CAUTION]
> Руководство предназначено **строго для модели Xiaomi Router BE3600 (RD15)** (версия с портом 2.5G; **не используйте на RD16**!).
> Выполняйте этапы строго по порядку, не пропускайте создание резервных копий и проверку контрольных сумм.

---

## Состав файлов для установки

После сборки в каталоге `bin/targets/ipq53xx/ipq53xx_32/` (или в релизном архиве) вам понадобятся три файла:

| Файл | Назначение |
| :--- | :--- |
| `openwrt-ipq53xx-xiaomi_rd15-u-boot.mbn` | Кастомный U-Boot с Webfailsafe (`192.168.1.1`) и безопасной прошивкой MIBIB |
| `openwrt-ipq53xx-xiaomi_rd15-mibib-full.mibib` | Полная таблица разделов (`rootfs` = **111.25 MiB**, `bdata` перенесён в конец флеша) |
| `*-xiaomi_rd15-squashfs-factory.ubi` | Образ прошивки OpenWrt (формат UBI) |

Посчитайте контрольные суммы локальных файлов на ПК (пригодятся для сверки):

**Linux / macOS (`sh`):**
```sh
sha256sum openwrt-ipq53xx-xiaomi_rd15-u-boot.mbn openwrt-ipq53xx-xiaomi_rd15-mibib-full.mibib *-squashfs-factory.ubi
```

**Windows (`PowerShell`):**
```powershell
Get-FileHash openwrt-ipq53xx-xiaomi_rd15-u-boot.mbn, openwrt-ipq53xx-xiaomi_rd15-mibib-full.mibib, *-squashfs-factory.ubi -Algorithm SHA256 | Format-Table -AutoSize
```

---

## Исходные требования и настройка SSH

* Маршрутизатор **Xiaomi Router BE3600 (RD15)** со стоковым U-Boot и установленной **стоковой прошивкой Xiaomi** или **OpenWrt**.
* Включённый доступ по **SSH** (`root@<IP_роутера>`, обычно `192.168.31.1` на стоке или `192.168.1.1` на OpenWrt).
* ПК с сетевым кабелем (для Webfailsafe) и не менее **150 МБ** свободного места для бэкапов.

При перепрошивке роутера меняется ключ хоста (что вызывает ошибку `REMOTE HOST IDENTIFICATION HAS CHANGED`), а стоковый SSH-сервер Xiaomi использует `ssh-rsa`, который в новых клиентах OpenSSH отключён по умолчанию. Чтобы команды работали и на стоке, и на OpenWrt без конфликта старых хэшей, задайте параметры SSH в терминале ПК:

**Linux / macOS (`sh`):**
```sh
export ROUTER_IP=192.168.31.1   # 192.168.31.1 на стоке или 192.168.1.1 на OpenWrt
export SSH_OPTS="-o HostKeyAlgorithms=+ssh-rsa -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
```

**Windows (`PowerShell`):**
```powershell
$ROUTER_IP = "192.168.31.1"     # 192.168.31.1 на стоке или 192.168.1.1 на OpenWrt
$SSH_OPTS = @("-o", "HostKeyAlgorithms=+ssh-rsa", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=NUL")
```

---

## Этап 1. Проверка разметки и снятие полных резервных копий

### 1.1. Проверка разделов, прав записи и активного слота

Подключитесь к роутеру и проверьте состояние флеш-памяти:

**Linux / macOS (`sh`):**
```sh
ssh $SSH_OPTS root@$ROUTER_IP '
echo "=== /proc/mtd ==="
cat /proc/mtd
echo "=== mtd2 (0:MIBIB) sha256 ==="
sha256sum /dev/mtd2
echo "=== mtd14 (0:APPSBL) flags ==="
cat /sys/class/mtd/mtd14/flags
echo "=== active APPSBL slot in 0:BOOTCONFIG (00=mtd14, 01=mtd15) ==="
dd if=/dev/mtd3 bs=1 skip=68 count=1 2>/dev/null | hexdump -C
echo "=== env boot vars ==="
echo "bootcmd=$(nvram get bootcmd 2>/dev/null || fw_printenv -n bootcmd 2>/dev/null)"
echo "flag_boot_rootfs=$(nvram get flag_boot_rootfs 2>/dev/null || fw_printenv -n flag_boot_rootfs 2>/dev/null)"
'
```

**Windows (`PowerShell`):**
```powershell
ssh @SSH_OPTS "root@$ROUTER_IP" 'echo "=== /proc/mtd ==="; cat /proc/mtd; echo "=== mtd2 (0:MIBIB) sha256 ==="; sha256sum /dev/mtd2; echo "=== mtd14 (0:APPSBL) flags ==="; cat /sys/class/mtd/mtd14/flags; echo "=== active APPSBL slot in 0:BOOTCONFIG (00=mtd14, 01=mtd15) ==="; dd if=/dev/mtd3 bs=1 skip=68 count=1 2>/dev/null | hexdump -C; echo "=== env boot vars ==="; echo "bootcmd=$(nvram get bootcmd 2>/dev/null || fw_printenv -n bootcmd 2>/dev/null)"; echo "flag_boot_rootfs=$(nvram get flag_boot_rootfs 2>/dev/null || fw_printenv -n flag_boot_rootfs 2>/dev/null)"'
```

Убедитесь в следующем (если что-то не совпадает — **остановитесь**):
1. На стоковой разметке индексы в `/proc/mtd` совпадают:
   * `mtd2` = `"0:MIBIB"`
   * `mtd3` = `"0:BOOTCONFIG"`, `mtd4` = `"0:BOOTCONFIG1"`
   * `mtd13` = `"0:APPSBLENV"`
   * `mtd14` = `"0:APPSBL"`, `mtd15` = `"0:APPSBL_1"`
   * `mtd17` = `"0:ART"`
   * `mtd19` = `"rootfs"`, `mtd20` = `"rootfs_1"`
   * `mtd21` = `"bdata"`, `mtd23` = `"overlay"`
2. **`sha256sum /dev/mtd2` строго совпадает со стоковой таблицей RD15:**
   * Ожидаемый хэш: **`b032da1f36d2f7753ebba0135b0c5163815a0bcca22a96e88ca1d6528818d4bb`** (24 раздела, `age 0/1`, 0 bad-блоков).
   * Если хэш отличается (и на роутере ещё не стоит новая разметка) — **остановитесь**, снимите бэкапы на шаге 1.2 и проверьте разметку перед прошивкой.
3. В `/sys/class/mtd/mtd14/flags` установлен бит записи `0x400` (например, `0x400` или `0xc00`).
4. Байт `primaryboot` по смещению `0x44` (`68`) в `0:BOOTCONFIG` равен **`00`** (активен основной слот `mtd14` = `0:APPSBL`). Если там `01` — активен резервный слот `mtd15` (`0:APPSBL_1`), не прошивайте `mtd14` без проверки.

### 1.2. Создание резервных копий на ПК

Создайте каталог `backups/` и сохраните копии всех ключевых разделов (расширения подобраны под фильтры Webfailsafe, включая `.bdata` для вкладки **BDATA**):

**Linux / macOS (`sh`):**
```sh
mkdir -p backups
for pair in \
  "mtd2:backup_mibib.mibib" \
  "mtd3:backup_bootconfig.bin" \
  "mtd4:backup_bootconfig1.bin" \
  "mtd13:backup_env.bin" \
  "mtd14:backup_uboot.mbn" \
  "mtd15:backup_uboot_1.mbn" \
  "mtd17:backup_art.bin" \
  "mtd19:backup_rootfs.ubi" \
  "mtd20:backup_rootfs_1.ubi" \
  "mtd21:backup_bdata.bdata" \
  "mtd23:backup_overlay.bin"
do
  dev="${pair%%:*}"
  out="backups/${pair#*:}"
  echo "Saving /dev/$dev -> $out ..."
  ssh $SSH_OPTS root@$ROUTER_IP "cat /dev/$dev" > "$out" || { echo "ERROR reading $dev"; break; }
done

ls -lh backups/
sha256sum backups/* > backups/SHA256SUMS
cat backups/SHA256SUMS
```

**Windows (`PowerShell`):**
> Для бинарного сохранения в PowerShell используется `cmd /c ... > file`, так как прямое перенаправление `>` в PowerShell портит бинарные потоки.
```powershell
New-Item -ItemType Directory -Force -Path backups | Out-Null
$parts = @(
  @("mtd2",  "backup_mibib.mibib"),
  @("mtd3",  "backup_bootconfig.bin"),
  @("mtd4",  "backup_bootconfig1.bin"),
  @("mtd13", "backup_env.bin"),
  @("mtd14", "backup_uboot.mbn"),
  @("mtd15", "backup_uboot_1.mbn"),
  @("mtd17", "backup_art.bin"),
  @("mtd19", "backup_rootfs.ubi"),
  @("mtd20", "backup_rootfs_1.ubi"),
  @("mtd21", "backup_bdata.bdata"),
  @("mtd23", "backup_overlay.bin")
)
foreach ($p in $parts) {
  $dev = $p[0]; $out = "backups\$($p[1])"
  Write-Host "Saving /dev/$dev -> $out ..."
  cmd /c "ssh -o HostKeyAlgorithms=+ssh-rsa -o StrictHostKeyChecking=no -o UserKnownHostsFile=NUL root@$ROUTER_IP cat /dev/$dev > $out"
  if ($LASTEXITCODE -ne 0) { Write-Error "ERROR reading $dev"; break }
}

Get-ChildItem backups\ | Format-Table Name, Length -AutoSize
Get-FileHash backups\* -Algorithm SHA256 | Out-File -Encoding utf8 backups\SHA256SUMS.txt
Get-Content backups\SHA256SUMS.txt
```

Убедитесь, что **все 11 файлов ненулевого размера** (`backup_mibib.mibib` — 1.0 MiB, `backup_uboot.mbn` — 1.0 MiB, `backup_rootfs.ubi` и `backup_rootfs_1.ubi` — по 42 MiB, `backup_art.bin` — 2.0 MiB, `backup_bdata.bdata` — 0.5 MiB), а хэш `backups/backup_mibib.mibib` равен **`b032da1f36d2f7753ebba0135b0c5163815a0bcca22a96e88ca1d6528818d4bb`**.

---

## Этап 2. Установка кастомного U-Boot

1. Передайте `openwrt-ipq53xx-xiaomi_rd15-u-boot.mbn` в `/tmp/uboot.mbn` на роутер и сверьте SHA-256:

   **Linux / macOS (`sh`):**
   ```sh
   UBOOT_IMG="openwrt-ipq53xx-xiaomi_rd15-u-boot.mbn"
   UBOOT_SIZE=$(wc -c < "$UBOOT_IMG")
   UBOOT_SHA=$(sha256sum "$UBOOT_IMG" | awk '{print $1}')
   echo "Local size=$UBOOT_SIZE sha256=$UBOOT_SHA"

   ssh $SSH_OPTS root@$ROUTER_IP 'cat > /tmp/uboot.mbn' < "$UBOOT_IMG"
   ssh $SSH_OPTS root@$ROUTER_IP 'sha256sum /tmp/uboot.mbn'
   ```

   **Windows (`PowerShell`):**
   ```powershell
   $UBOOT_IMG = "openwrt-ipq53xx-xiaomi_rd15-u-boot.mbn"
   $UBOOT_SIZE = (Get-Item $UBOOT_IMG).Length
   $UBOOT_SHA = (Get-FileHash $UBOOT_IMG -Algorithm SHA256).Hash.ToLower()
   Write-Host "Local size=$UBOOT_SIZE sha256=$UBOOT_SHA"

   scp -O @SSH_OPTS $UBOOT_IMG "root@${ROUTER_IP}:/tmp/uboot.mbn"
   ssh @SSH_OPTS "root@$ROUTER_IP" "sha256sum /tmp/uboot.mbn"
   ```

   Убедитесь, что хэш `/tmp/uboot.mbn` на роутере совпадает с локальным `$UBOOT_SHA`.

2. Запишите U-Boot в основной слот `/dev/mtd14` и проверьте запись обратным чтением (**резервный `/dev/mtd15` не трогаем!** Указывайте именно путь `/dev/mtd14`, а не `"0:APPSBL"`, так как утилита `mtd` трактует `:` как разделитель списка разделов):

   **Linux / macOS (`sh`):**
   ```sh
   ssh $SSH_OPTS root@$ROUTER_IP 'mtd write /tmp/uboot.mbn /dev/mtd14 && sync'
   ssh $SSH_OPTS root@$ROUTER_IP "dd if=/dev/mtd14 bs=1 count=$UBOOT_SIZE 2>/dev/null | sha256sum && rm -f /tmp/uboot.mbn"
   ```

   **Windows (`PowerShell`):**
   ```powershell
   ssh @SSH_OPTS "root@$ROUTER_IP" "mtd write /tmp/uboot.mbn /dev/mtd14 && sync"
   ssh @SSH_OPTS "root@$ROUTER_IP" "dd if=/dev/mtd14 bs=1 count=$UBOOT_SIZE 2>/dev/null | sha256sum && rm -f /tmp/uboot.mbn"
   ```

   Выведенный SHA-256 должен совпадать с `$UBOOT_SHA`.

3. **Войдите в Webfailsafe:**
   * Выключите питание роутера.
   * Подключите ПК кабелем к любому LAN-порту (1–4) роутера.
   * Зажмите кнопку **Reset**, подайте питание и удерживайте кнопку **3–5 секунд**, пока не заморгает индикатор.
   * Откройте в браузере **`http://192.168.1.1`** (IP выдаётся встроенным DHCP-сервером на всех портах 1–4; при необходимости задайте ПК статический IP `192.168.1.2 / 255.255.255.0`).

---

## Этап 3. Прошивка полной таблицы разделов (`openwrt-ipq53xx-xiaomi_rd15-mibib-full.mibib`)

1. В Webfailsafe откройте вкладку **Partition Table**.
2. Выберите файл **`openwrt-ipq53xx-xiaomi_rd15-mibib-full.mibib`** и запустите прошивку.
   * *Как это работает под капотом*: U-Boot сам проверит образ по правилам SBL1, **автоматически перенесёт `bdata`** со старого адреса (`0x6440000`) в конец флеша (`0x7f80000`) с проверкой IEEE CRC32 и обратным чтением, а затем поблочно запишет `0:MIBIB` (сначала копию 1, затем копию 0) и выполнит `mibib_reload`. Если при переносе `bdata` возникнет любая ошибка, прошивка прервётся до изменения `0:MIBIB`.
3. При желании проверьте лог в **Web Terminal** (`term.html`).
4. Перезагрузите роутер и **снова войдите в Webfailsafe** (с удержанием **Reset** 3–5 секунд), чтобы SBL1 загрузил новую таблицу разделов из флеша при старте.
5. Откройте **Web Terminal** и выполните:
   ```text
   smeminfo
   ```
   Убедитесь, что отображается новая полная разметка:
   * `rootfs`: Start `0x1040000`, Size **`0x6f40000`** (**111.25 MiB**)
   * `bdata`: Start `0x7f80000`, Size **`0x80000`** (**0.50 MiB**)

---

## Этап 4. Прошивка OpenWrt

1. Перейдите во вкладку **Firmware** в Webfailsafe.
2. Выберите образ **`*-xiaomi_rd15-squashfs-factory.ubi`** и запустите прошивку.
3. Дождитесь завершения записи и автоматической перезагрузки роутера в OpenWrt.

---

## Этап 5. Проверка работы OpenWrt

После загрузки OpenWrt подключитесь к роутеру по SSH (`192.168.1.1`):

**Linux / macOS (`sh`):**
```sh
export ROUTER_IP=192.168.1.1
ssh $SSH_OPTS root@$ROUTER_IP '
cat /proc/mtd
df -h / /overlay
ubinfo -a | grep -E "UBI version|Count of|Name:|Size:"
fw_printenv bootargs fsbootargs
'
```

**Windows (`PowerShell`):**
```powershell
$ROUTER_IP = "192.168.1.1"
ssh @SSH_OPTS "root@$ROUTER_IP" 'cat /proc/mtd; df -h / /overlay; ubinfo -a | grep -E "UBI version|Count of|Name:|Size:"; fw_printenv bootargs fsbootargs'
```

Проверьте:
1. В `/proc/mtd`: `rootfs` имеет размер `06f40000` (111.25 MiB), `bdata` — последний раздел (`00080000`).
2. В `df -h`: `/overlay` расширен почти на весь свободный объём 111.25 MiB раздела (за вычетом ядра, SquashFS и служебных блоков UBI).
3. `fw_printenv bootargs fsbootargs` выводит чистые значения:
   * `bootargs=console=ttyMSM0,115200n8 earlycon keep_bootcon`
   * `fsbootargs=ubi.mtd=rootfs root=mtd:ubi_rootfs rootfstype=squashfs`
4. Выполните контрольную перезагрузку (`reboot`) и убедитесь, что роутер штатно запускается без удержания **Reset**.

---

## Этап 6. Полное восстановление исходного состояния (откат на сток)

> [!IMPORTANT]
> Восстанавливайте компоненты **строго в указанном порядке**:
> сначала таблица разделов `backup_mibib.mibib` → перезаход в Webfailsafe → оба слота прошивки `rootfs` и `rootfs_1` (и при необходимости `overlay` **до загрузки системы**) → и **в самом конце** стоковый U-Boot `backup_uboot.mbn`.

### 6.1. Возврат стоковой таблицы разделов (`backups/backup_mibib.mibib`)
1. Войдите в Webfailsafe (удерживая **Reset** при включении) и откройте `http://192.168.1.1`.
2. Перейдите во вкладку **Partition Table** и прошейте **`backups/backup_mibib.mibib`**. U-Boot автоматически мигрирует `bdata` обратно из `0x7f80000` на стоковый адрес `0x6440000` с проверкой CRC32 перед перезаписью `0:MIBIB`.
3. Перезагрузите роутер и **снова войдите в Webfailsafe** (с зажатым **Reset**).
4. Откройте **Web Terminal** и проверьте через `smeminfo`, что вернулась стоковая разметка:
   * `rootfs`: Size **`0x2a00000`** (42 MiB)
   * `rootfs_1`: Size **`0x2a00000`** (42 MiB)
   * `bdata`: Start **`0x6440000`**, Size **`0x80000`**

### 6.2. Восстановление обоих исходных слотов прошивки (`rootfs` и `rootfs_1`)
> Перед началом отключите **Auto Reboot** в интерфейсе Webfailsafe (или повторно входите в Webfailsafe кнопкой **Reset** после первого слота).

1. **Первый слот (`rootfs`):**
   * В **Web Terminal** проверьте значение `flag_dual_rootfs`:
     ```text
     printenv flag_dual_rootfs
     ```
     Ожидаемый вывод — `## Error: "flag_dual_rootfs" not defined` или `flag_dual_rootfs=0`. Если переменная равна `1` (или любому ненулевому значению), очистите её в оперативной памяти (**без `saveenv`**):
     ```text
     setenv flag_dual_rootfs
     ```
     После повторного `printenv flag_dual_rootfs` должно вывести `## Error: "flag_dual_rootfs" not defined`.
   * Во вкладке **Firmware** прошейте **`backups/backup_rootfs.ubi`** (запишется в `rootfs`).
2. **Второй слот (`rootfs_1`):**
   * Если роутер перезагрузился — снова войдите в Webfailsafe с зажатым **Reset**.
   * В **Web Terminal** временно разрешите выбор второго слота (**без `saveenv`** — значения действуют только в RAM до перезагрузки):
     ```text
     setenv flag_dual_rootfs 1
     setenv flag_boot_rootfs 1
     ```
   * Во вкладке **Firmware** прошейте **`backups/backup_rootfs_1.ubi`** (запишется в `rootfs_1`).

### 6.3. Опционально: восстановление или очистка раздела `overlay` (до возврата стокового U-Boot и загрузки ОС)
> [!NOTE]
> После загрузки стоковой прошивки или OpenWrt раздел `overlay` (`/dev/mtd23`) подключается к UBI и монтируется как `/data`, поэтому запись в него через `mtd write` из запущенной системы заблокирована. Восстанавливать или очищать `overlay` нужно **именно на этом шаге** из U-Boot (пока система не загружена и возвращена стоковая таблица разделов).

Откройте **Web Terminal** (или UART-консоль U-Boot) и выберите нужный вариант:
* **Вариант А — очистить `overlay` (если старые данные `/data` не нужны; удалит остатки прежнего UBI из конца флеша):**
  ```text
  flasherase overlay
  ```
* **Вариант Б — восстановить бэкап `backups/backup_overlay.bin` по TFTP:**
  Запустите на ПК (с адресом `192.168.1.2`) TFTP-сервер с файлом `backup_overlay.bin` в корневом каталоге (при другом IP ПК предварительно задайте `setenv serverip <IP_ПК>` без `saveenv`) и выполните в **Web Terminal**:
  ```text
  tftpboot 0x44000000 backup_overlay.bin && flash overlay 0x44000000 $filesize
  ```

### 6.4. Возврат стокового U-Boot (`backups/backup_uboot.mbn`)
1. Откройте вкладку **U-Boot** в Webfailsafe (при необходимости включите **Auto Reboot**).
2. Выберите **`backups/backup_uboot.mbn`** и запустите прошивку.
3. После перезагрузки роутер запустится со стоковым U-Boot в вашу исходную систему.

### 6.5. Опционально: восстановление `bdata` и `0:APPSBLENV`
* Восстановить `bdata` при необходимости можно в Webfailsafe через вкладку **BDATA** (файл `backups/backup_bdata.bdata`) до шага 6.4.
* После загрузки исходной системы по SSH при необходимости можно восстановить точную копию окружения `0:APPSBLENV` (`/dev/mtd13`):

  **Linux / macOS (`sh`):**
  ```sh
  ssh $SSH_OPTS root@$ROUTER_IP 'cat > /tmp/backup_env.bin' < backups/backup_env.bin
  ssh $SSH_OPTS root@$ROUTER_IP 'mtd write /tmp/backup_env.bin /dev/mtd13 && reboot'
  ```

  **Windows (`PowerShell`):**
  ```powershell
  scp -O @SSH_OPTS backups\backup_env.bin "root@${ROUTER_IP}:/tmp/backup_env.bin"
  ssh @SSH_OPTS "root@$ROUTER_IP" "mtd write /tmp/backup_env.bin /dev/mtd13 && reboot"
  ```
