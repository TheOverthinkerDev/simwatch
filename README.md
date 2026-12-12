# SimWatch

Module KernelSU / Magisk ghi log liên tục để tìm nguyên nhân **SIM mất sóng** trên Android có root. Viết cho Redmi K40S / POCO F4 (`munch`) chạy ROM port HyperOS 4 (Android 17) với modem Qualcomm, nhưng phần lớn chạy được trên các máy Android khác.

*A KernelSU/Magisk module that continuously logs per-SIM service state, signal, IMS/VoLTE registration, modem and `com.android.phone` crashes, and snapshots radio/kernel logs whenever SIM1 drops, so you can tell a software bug from plain bad coverage.*

## Ghi những gì

Tất cả nằm trong `/sdcard/SimWatch/`:

| File | Nội dung |
|---|---|
| `state_YYYYMMDD.csv` | Mỗi 10 giây, mỗi SIM một dòng: trạng thái thoại/dữ liệu, công nghệ mạng, nhà mạng, kênh (EARFCN/UARFCN), RSRP/RSRQ/SINR hoặc RSCP/Ec/No, mức vạch, trạng thái thẻ, PID `com.android.phone`, chế độ máy bay, màn hình, số lần modem crash. Giữ 14 ngày. |
| `events.log` | Sự kiện: SIM đổi trạng thái hay đổi công nghệ mạng, `PHONE_RESTART`, `SIM_STATE`, `MODEM_CRASH`, máy bay, màn hình; IMS/VoLTE đăng ký hoặc huỷ đăng ký (kèm mã SIP), VoPS, MIUI tự khôi phục VoLTE. Dòng `START` ghi thêm `prev_tick` (lần cuối bản chạy trước còn ghi) và `boot=new/same` (máy có khởi động lại không); `SLOTn_INIT` ghi SIM đang mất sóng sẵn lúc SimWatch bắt đầu ghi. |
| `snapshots/<thời gian>_<lý do>/` | Chụp ngay lúc SIM1 mất sóng, phone khởi động lại, thẻ SIM đổi trạng thái hoặc modem crash: `telephony.registry`, 4000 dòng log radio, crash, main/system, dmesg, props. Giữ 200 bản. |
| `radio/radio.log*` | Log radio liên tục, xoay vòng 20 × 4 MB. Trên K40S với hai SIM, chừng đó chỉ giữ được khoảng 6–7 giờ. |
| `crash/`, `kernel.log` | Buffer crash, và dmesg đã lọc (esoc/mhi/uim/qmi/modem…). |

## Xem kết quả

- **WebUI** (KernelSU/ReSukiSU → Module → SimWatch): công tắc ghi log, sóng hiện tại của hai SIM (băng tần, kênh, RSRP/RSRQ/SINR), biểu đồ số phút mất sóng theo từng nửa giờ của mỗi ngày, số liệu từ khi bắt đầu ghi, danh sách các lần mất sóng kèm băng tần và RSRP ngay trước đó, nhật ký sự kiện có bộ lọc, nút xuất báo cáo và xoá log. Giao diện có bản sáng và bản tối theo cài đặt của máy.
- **Nút Action**: in tóm tắt và đóng gói `/sdcard/Download/SimWatch_report_<thời gian>.tar.gz`.
- Dòng lệnh:
  ```sh
  su -c "MODDIR=/data/adb/modules/simwatch sh /data/adb/modules/simwatch/simwatch.sh summary"
  ```
  Các lệnh khác: `start | stop | restart | status | report | clear`.

  Hai lệnh cho máy đọc (WebUI dùng): `summary kv` in bản tóm tắt thành các dòng `tên|giá trị|…`, gồm tối đa 40 lần mất sóng gần nhất của mỗi SIM; `day [YYYYMMDD]` in 48 ô nửa giờ của một ngày cho mỗi SIM, mỗi ô là `số giây có ghi log:số giây mất sóng`.

Phần tóm tắt cho biết, với mỗi SIM: số lần và tổng thời gian mất sóng, mỗi lần do phone crash hay do sóng/modem; số lần và thời gian mất đăng ký IMS/VoLTE, các mã SIP mạng trả về, số lần MIUI tự khôi phục, số lần VoPS=false.

Thời gian mất sóng chỉ tính lúc SimWatch thực sự đang ghi:

- Lần mất sóng đang dở mà SimWatch bị tắt hoặc khởi động lại thì được đóng ở thời điểm cuối cùng còn ghi, và hiện là "mất ít nhất …". Nếu sau đó SIM vẫn mất và quãng không ghi không quá 15 phút, phần sau được nối vào cùng lần đó.
- Thoại báo `IN_SERVICE` nhưng không có ô nào (RAT `IWLAN`, không có tín hiệu) không tính là có sóng lại. Trạng thái này hay xuất hiện 10–20 giây giữa lúc mất sóng khi máy đang nối Wi-Fi.
- `POWER_OFF` (chế độ máy bay) không tính là mất sóng.
- Khi máy ngủ sâu, vòng lặp 10 giây dừng theo. Sự kiện xảy ra trong lúc đó chỉ được ghi khi máy thức, nên một lần mất sóng bắt đầu và kết thúc trọn trong lúc ngủ sẽ không thấy.

## Cách nó chạy

- `service.sh` chờ máy khởi động xong và `/sdcard` sẵn sàng, xoá các file PID cũ, rồi chạy daemon. Lệnh `stop` được giữ qua các lần khởi động lại.
- Daemon tự chuyển ra cgroup gốc. Nếu được bật từ WebUI, nó sẽ nằm trong cgroup của app quản lý root và bị Android đóng băng khi app đó chạy nền.
- Một PID chỉ được coi là của SimWatch khi `/proc/PID/cmdline` khớp, vì sau khi khởi động lại, PID cũ có thể đã thuộc về tiến trình khác.
- IMS: một tiến trình con đọc `logcat -b radio -v threadtime` theo thời gian thực, lấy các dòng `ImsPhone[n] … handleImsRegistered … imsTransportType=WWAN|WLAN` và `MiuiImsRegControllerImpl[n]` (huỷ đăng ký, VoPS, `doRecovery`). Trên ROM không phải MIUI/HyperOS, phần IMS sẽ không có dữ liệu.
- **RESCAN** (thử nghiệm, mặc định tắt): khi SIM1 mất sóng liên tục 90 giây, nó tạm bỏ NR khỏi cấu hình mạng của SIM1 rồi trả lại, để ép modem dò mạng. Trên máy thử, 38 lần ép không rút ngắn được lần mất sóng nào: modem vẫn ở `NOT_REG_MT_NOT_SEARCHING_OP`. Một lần còn để SIM1 thiếu NR khi daemon bị khởi động lại giữa chừng. Muốn bật thì chạy `touch /data/adb/simwatch/rescan_on`.

## Đọc kết quả thế nào (kinh nghiệm trên K40S)

- SIM1 mất sóng trong khi PID `com.android.phone` đổi, hoặc có `PHONE_RESTART`: lỗi phần mềm. Trên máy thử đó là `NoSuchMethodError hasRemote()`, đã sửa bằng [lyra-hasremote-fix](https://github.com/TheOverthinkerDev/lyra-hasremote-fix).
- Mất sóng mà không có crash nào, RSRP quanh -125 đến -130 dBm, trong khi SIM kia ở cùng chỗ có sóng tốt (cùng băng tần mạnh hơn hơn 10 dB): đó là vùng phủ của nhà mạng.
- `RILJ: Unable to complete updateImsRegistrationInfo because service IMS is not available` và `qcril_qmi_imss_command_cb: Req ID: 0 not found` chỉ là log thừa, xuất hiện khi vendor cũ (radio HAL HIDL, không có `IRadioIms`) chạy với framework Android 14 trở lên.
- SIM ở 3G thì IMS bị huỷ đăng ký là bình thường. Vì vậy thời gian "mất VoLTE" trong tóm tắt có tính cả lúc SIM ở 3G.

## Build

```sh
python build.py      # -> build/SimWatch-<version>.zip
```

Cài: KernelSU / Magisk → Module → Cài đặt từ bộ nhớ → khởi động lại.

WebUI nằm trong `module/webroot`: `index.html` là trang SimWatch; `ui.css`, `ui.js` và `fonts/` là bộ giao diện dùng chung với module gộp K40S Fixes (build của module đó lấy cả thư mục `webroot` từ zip này). Phông Be Vietnam Pro và JetBrains Mono đi kèm theo giấy phép SIL OFL 1.1, xem `module/webroot/fonts/README.txt`.

## Gỡ

Gỡ module rồi khởi động lại. Log trong `/sdcard/SimWatch` không bị xoá tự động: xoá tay, hoặc dùng lệnh `clear` trước khi gỡ.

## Lưu ý

- Log có thể chứa số điện thoại hoặc mã ô mạng trong snapshot và log radio. Hãy xem lại trước khi chia sẻ báo cáo.
- Bộ nhớ dùng tối đa khoảng 130 MB.
