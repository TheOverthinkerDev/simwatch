#!/system/bin/sh
MODDIR=${0%/*}
echo "Trạng thái: $(MODDIR=$MODDIR sh $MODDIR/simwatch.sh status)"
echo
MODDIR=$MODDIR sh $MODDIR/simwatch.sh summary
echo
echo "Đang đóng gói báo cáo..."
echo "Đã lưu: $(MODDIR=$MODDIR sh $MODDIR/simwatch.sh report)"
