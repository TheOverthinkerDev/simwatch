#!/system/bin/sh
MODDIR=${0%/*}
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 5; done
# chờ /sdcard sẵn sàng (sau khi mở khoá máy lần đầu)
until [ -d /sdcard/Android ]; do sleep 5; done
mkdir -p /data/adb/simwatch
# PID của lần khởi động trước đã vô nghĩa (có thể trùng tiến trình khác)
rm -f /data/adb/simwatch/*.pid
# mặc định bật; tắt bằng: simwatch.sh stop (giữ trạng thái tắt qua reboot)
[ -f /data/adb/simwatch/disabled ] && exit 0
touch /data/adb/simwatch/enabled
MODDIR=$MODDIR sh $MODDIR/simwatch.sh start
