/*
 * applespi-haptic for Windows: haptic click for the Force Touch trackpad on
 * the 12-inch MacBook (MacBook8,1) under Boot Camp.
 *
 * One WDM driver, two roles:
 *  - function driver for the Force Touch actuator, Apple SPI interface 3
 *    (SPI\VID_05AC&PID_0272&MI_03, which Apple's own INF leaves without a
 *    driver). It switches the actuator to host-controlled mode (feature
 *    report 0x21 = 1) and plays the click waveform (output report 0x53).
 *  - lower filter on the trackpad, interface 2 (MI_02), installed below
 *    Apple's AppleSPITrackpad filter. It watches the raw trackpad frames
 *    (IOCTL_HID_READ_REPORT completions from Apple's PDO), whose byte 1 is
 *    the physical "clicked" bit, and passes everything through unchanged.
 *
 * On each change of that bit the driver plays the press or release waveform.
 * Settings: HKLM\SYSTEM\CurrentControlSet\Services\MbHaptic\Config
 *   enabled (1), strength (150), softness (32, higher is softer),
 *   release (1), test_on_start (0),
 *   click_pressure (0 = the trackpad firmware decides; otherwise the total
 *     finger pressure that makes a click: we then rewrite the clicked bits
 *     in the frame, so Windows clicks at our threshold too),
 *   release_percent (60: the click lets go below this share of click_pressure).
 * They are re-read every few seconds while the trackpad is in use.
 * Diagnostics: ...\MbHaptic\Parameters.
 *
 * Protocol (Apple SPI interface 3, report 0x53 click waveform) from the Linux
 * applespi-haptic work: https://github.com/ukbodypilot/applespi-haptic
 * Waveform originally from AsahiLinux/linux#573.
 */
#include <ntddk.h>

#define HID_CTL_CODE(id)    CTL_CODE(FILE_DEVICE_KEYBOARD, (id), METHOD_NEITHER, FILE_ANY_ACCESS)
#define HID_IN_CTL_CODE(id) CTL_CODE(FILE_DEVICE_KEYBOARD, (id), METHOD_IN_DIRECT, FILE_ANY_ACCESS)
#define MB_IOCTL_HID_READ_REPORT  HID_CTL_CODE(2)
#define MB_IOCTL_HID_WRITE_REPORT HID_CTL_CODE(3)
#define MB_IOCTL_HID_SET_FEATURE  HID_IN_CTL_CODE(100)

#define MB_TAG 'hbMb'
#define MB_MODE_REFRESH_100NS (30LL * 10000000LL)

typedef struct {
	PUCHAR reportBuffer;
	ULONG reportBufferLen;
	UCHAR reportId;
} MB_HID_XFER_PACKET;

enum { ROLE_ACTUATOR = 1, ROLE_TRACKPAD = 2 };
enum { EV_NONE = 0, EV_PRESS = 1, EV_RELEASE = 2 };

typedef struct {
	ULONG Role;
	PDEVICE_OBJECT Self;
	PDEVICE_OBJECT Lower;
	IO_REMOVE_LOCK RemoveLock;
	PIO_WORKITEM Work;
} MB_EXT;

static UNICODE_STRING g_regPath;
static WCHAR g_regBuf[260];

/* Settings, read at actuator start. */
static ULONG g_enabled = 1, g_strength = 150, g_softness = 32, g_release = 1, g_test = 0;
static volatile LONG g_clickP, g_releasePct = 60;

/* Frame layout (Apple SPI trackpad, same as Linux applespi's touchpad_protocol). */
#define TP_CLICKED      1
#define TP_NFINGERS     30
#define TP_CLICKED2     31
#define TP_FINGERS      46
#define TP_FINGER_SIZE  30
#define TP_PRESSURE     26

/* The actuator, once started. Protected by g_actLock; users take its remove lock. */
static KSPIN_LOCK g_actLock;
static MB_EXT *g_act;

static volatile LONG g_workQueued;
static volatile LONG g_pending = EV_NONE;
static volatile LONG g_lastClicked;
static LONGLONG g_lastMode;

/* Diagnostics. */
static volatile LONG g_reads, g_readsBad, g_presses, g_releases, g_sendFail, g_modeSends;
static volatile LONG g_diagQueued;
static volatile LONG g_codes[8], g_codeCounts[8];
/* Pressure calibration: total pressure at the firmware's own press/release edges. */
static volatile LONG g_fwPressP[4], g_fwRelP[4], g_fwPressN, g_fwRelN, g_peakP, g_touchP;
static volatile LONG g_ourClicked, g_lastFw;
/* Peak pressure of the press in progress, and of the last finished one (for the settings app). */
static volatile LONG g_curPeak, g_lastPressPeak, g_pressDirty;

static const UCHAR k_wave[] = { 0x03, 0x02, 0x22, 0x48, 0x49, 0x01, 0x04, 0x60,
				0x17, 0x2d, 0x03, 0x02, 0x18, 0x32, 0x1e };

/* ---- registry ---------------------------------------------------------- */

static HANDLE MbOpenSub(PCWSTR subName, BOOLEAN create)
{
	OBJECT_ATTRIBUTES oa;
	HANDLE svc = NULL, sub = NULL;
	UNICODE_STRING name;
	ULONG disp;
	NTSTATUS st;

	InitializeObjectAttributes(&oa, &g_regPath, OBJ_KERNEL_HANDLE | OBJ_CASE_INSENSITIVE, NULL, NULL);
	if (!NT_SUCCESS(ZwOpenKey(&svc, KEY_ALL_ACCESS, &oa)))
		return NULL;
	RtlInitUnicodeString(&name, subName);
	InitializeObjectAttributes(&oa, &name, OBJ_KERNEL_HANDLE | OBJ_CASE_INSENSITIVE, svc, NULL);
	if (create)
		st = ZwCreateKey(&sub, KEY_ALL_ACCESS, &oa, 0, NULL, REG_OPTION_NON_VOLATILE, &disp);
	else
		st = ZwOpenKey(&sub, KEY_READ, &oa);
	ZwClose(svc);
	return NT_SUCCESS(st) ? sub : NULL;
}

static void MbRecord(PCWSTR name, ULONG value)
{
	UNICODE_STRING val;
	HANDLE k = MbOpenSub(L"Parameters", TRUE);

	if (!k)
		return;
	RtlInitUnicodeString(&val, name);
	ZwSetValueKey(k, &val, 0, REG_DWORD, &value, sizeof(value));
	ZwClose(k);
}

static ULONG MbParam(PCWSTR name, ULONG def)
{
	UCHAR buf[sizeof(KEY_VALUE_PARTIAL_INFORMATION) + sizeof(ULONG)];
	PKEY_VALUE_PARTIAL_INFORMATION kv = (PKEY_VALUE_PARTIAL_INFORMATION)buf;
	UNICODE_STRING val;
	ULONG got, out = def;
	HANDLE k = MbOpenSub(L"Config", FALSE);

	if (!k)
		return def;
	RtlInitUnicodeString(&val, name);
	if (NT_SUCCESS(ZwQueryValueKey(k, &val, KeyValuePartialInformation, kv, sizeof(buf), &got)) &&
	    kv->Type == REG_DWORD && kv->DataLength == sizeof(ULONG))
		out = *(ULONG *)kv->Data;
	ZwClose(k);
	return out;
}

static void MbDumpDiag(void)
{
	MbRecord(L"reads", (ULONG)g_reads);
	MbRecord(L"reads_bad", (ULONG)g_readsBad);
	MbRecord(L"presses", (ULONG)g_presses);
	MbRecord(L"releases", (ULONG)g_releases);
	MbRecord(L"send_fail", (ULONG)g_sendFail);
	MbRecord(L"mode_sends", (ULONG)g_modeSends);
	{
		static const PCWSTR pn[4] = { L"fw_press_p0", L"fw_press_p1", L"fw_press_p2", L"fw_press_p3" };
		static const PCWSTR rn[4] = { L"fw_release_p0", L"fw_release_p1", L"fw_release_p2", L"fw_release_p3" };
		int i;

		for (i = 0; i < 4; i++) {
			MbRecord(pn[i], (ULONG)g_fwPressP[i]);
			MbRecord(rn[i], (ULONG)g_fwRelP[i]);
		}
		MbRecord(L"fw_press_n", (ULONG)g_fwPressN);
		MbRecord(L"peak_p", (ULONG)g_peakP);
		MbRecord(L"touch_p", (ULONG)g_touchP);
		MbRecord(L"click_pressure_now", (ULONG)g_clickP);
	}
	{
		static const PCWSTR cn[8] = { L"ioctl0", L"ioctl1", L"ioctl2", L"ioctl3", L"ioctl4", L"ioctl5", L"ioctl6", L"ioctl7" };
		static const PCWSTR nn[8] = { L"ioctl0_n", L"ioctl1_n", L"ioctl2_n", L"ioctl3_n", L"ioctl4_n", L"ioctl5_n", L"ioctl6_n", L"ioctl7_n" };
		int i;

		for (i = 0; i < 8 && g_codes[i]; i++) {
			MbRecord(cn[i], (ULONG)g_codes[i]);
			MbRecord(nn[i], (ULONG)g_codeCounts[i]);
		}
	}
}

/* Count each internal IOCTL code the trackpad stack sends (lock-free, any IRQL). */
static void MbCountCode(ULONG code)
{
	int i;

	for (i = 0; i < 8; i++) {
		LONG c = g_codes[i];

		if (c == (LONG)code || (c == 0 && (InterlockedCompareExchange(&g_codes[i], (LONG)code, 0) == 0 ||
						    g_codes[i] == (LONG)code))) {
			InterlockedIncrement(&g_codeCounts[i]);
			return;
		}
	}
}

static void MbLoadConfig(void)
{
	ULONG v;

	g_enabled = MbParam(L"enabled", 1);
	g_strength = MbParam(L"strength", 150) & 0xff;
	g_softness = MbParam(L"softness", 32) & 0xff;
	g_release = MbParam(L"release", 1);
	g_test = MbParam(L"test_on_start", 0);
	v = MbParam(L"click_pressure", 0);
	InterlockedExchange(&g_clickP, (LONG)(v > 0xfffff ? 0xfffff : v));
	v = MbParam(L"release_percent", 60);
	InterlockedExchange(&g_releasePct, (LONG)(v < 10 || v > 100 ? 60 : v));
}

/* ---- talking to the actuator (PASSIVE_LEVEL) ---------------------------- */

static NTSTATUS MbDone(PDEVICE_OBJECT dev, PIRP irp, PVOID ctx)
{
	UNREFERENCED_PARAMETER(dev);
	UNREFERENCED_PARAMETER(irp);
	KeSetEvent((PKEVENT)ctx, IO_NO_INCREMENT, FALSE);
	return STATUS_MORE_PROCESSING_REQUIRED;
}

/* Send one HID report to Apple's PDO; the buffer starts with the report ID. */
static NTSTATUS MbSend(PDEVICE_OBJECT lower, ULONG code, const UCHAR *data, ULONG len)
{
	MB_HID_XFER_PACKET *pkt;
	PIO_STACK_LOCATION sl;
	LARGE_INTEGER to;
	KEVENT ev;
	NTSTATUS st;
	PIRP irp;

	if (len > 64)
		return STATUS_INVALID_PARAMETER;
	pkt = ExAllocatePoolWithTag((POOL_TYPE)512 /* NonPagedPoolNx */, sizeof(*pkt) + 64, MB_TAG);
	if (!pkt)
		return STATUS_INSUFFICIENT_RESOURCES;
	RtlZeroMemory(pkt, sizeof(*pkt) + 64);
	pkt->reportBuffer = (PUCHAR)(pkt + 1);
	RtlCopyMemory(pkt->reportBuffer, data, len);
	pkt->reportBufferLen = len;
	pkt->reportId = data[0];

	irp = IoAllocateIrp(lower->StackSize, FALSE);
	if (!irp) {
		ExFreePoolWithTag(pkt, MB_TAG);
		return STATUS_INSUFFICIENT_RESOURCES;
	}
	irp->UserBuffer = pkt;
	irp->AssociatedIrp.SystemBuffer = pkt;
	irp->RequestorMode = KernelMode;
	irp->Tail.Overlay.Thread = PsGetCurrentThread();
	irp->IoStatus.Status = STATUS_NOT_SUPPORTED;

	sl = IoGetNextIrpStackLocation(irp);
	sl->MajorFunction = IRP_MJ_INTERNAL_DEVICE_CONTROL;
	sl->Parameters.DeviceIoControl.IoControlCode = code;
	sl->Parameters.DeviceIoControl.InputBufferLength = sizeof(*pkt);
	sl->Parameters.DeviceIoControl.OutputBufferLength = sizeof(*pkt);
	sl->Parameters.DeviceIoControl.Type3InputBuffer = pkt;

	KeInitializeEvent(&ev, NotificationEvent, FALSE);
	IoSetCompletionRoutine(irp, MbDone, &ev, TRUE, TRUE, TRUE);
	st = IoCallDriver(lower, irp);
	if (st == STATUS_PENDING) {
		to.QuadPart = -10000000LL; /* 1 s */
		if (KeWaitForSingleObject(&ev, Executive, KernelMode, FALSE, &to) == STATUS_TIMEOUT) {
			IoCancelIrp(irp);
			KeWaitForSingleObject(&ev, Executive, KernelMode, FALSE, NULL);
		}
	}
	st = irp->IoStatus.Status;
	IoFreeIrp(irp);
	ExFreePoolWithTag(pkt, MB_TAG);
	return st;
}

static void MbSetHostMode(PDEVICE_OBJECT lower)
{
	static const UCHAR mode[] = { 0x21, 0x01 };
	LARGE_INTEGER now;

	MbSend(lower, MB_IOCTL_HID_SET_FEATURE, mode, sizeof(mode));
	InterlockedIncrement(&g_modeSends);
	KeQuerySystemTime(&now);
	g_lastMode = now.QuadPart;
}

static void MbPlay(PDEVICE_OBJECT lower, LONG ev)
{
	UCHAR msg[4 + sizeof(k_wave)];
	ULONG len = 4;
	LARGE_INTEGER now;

	KeQuerySystemTime(&now);
	if (now.QuadPart - g_lastMode > MB_MODE_REFRESH_100NS)
		MbSetHostMode(lower);

	msg[0] = 0x53;
	msg[1] = 0x01;
	msg[2] = (UCHAR)g_strength;
	msg[3] = (UCHAR)g_softness;
	if (ev == EV_PRESS) {
		RtlCopyMemory(msg + 4, k_wave, sizeof(k_wave));
		len += sizeof(k_wave);
	}
	if (!NT_SUCCESS(MbSend(lower, MB_IOCTL_HID_WRITE_REPORT, msg, len)))
		InterlockedIncrement(&g_sendFail);
}

/* Work item: play whatever click is pending, at PASSIVE_LEVEL. */
static VOID MbWork(PDEVICE_OBJECT dev, PVOID ctx)
{
	MB_EXT *act = dev->DeviceExtension;
	LONG ev;

	UNREFERENCED_PARAMETER(ctx);
	for (;;) {
		ev = InterlockedExchange(&g_pending, EV_NONE);
		if (ev == EV_NONE) {
			InterlockedExchange(&g_workQueued, 0);
			/* An event may have arrived after the exchange above. */
			if (g_pending == EV_NONE || InterlockedCompareExchange(&g_workQueued, 1, 0) != 0)
				break;
			continue;
		}
		MbPlay(act->Lower, ev);
	}
	if (InterlockedExchange(&g_pressDirty, 0)) {
		MbRecord(L"last_press_p", (ULONG)g_lastPressPeak);
		MbRecord(L"presses", (ULONG)g_presses);
		MbLoadConfig();
	}
	if (InterlockedExchange(&g_diagQueued, 0)) {
		MbLoadConfig();
		MbDumpDiag();
	}
	IoReleaseRemoveLock(&act->RemoveLock, act->Work);
}

/* Called from the trackpad's read completion, possibly at DISPATCH_LEVEL.
 * ev == EV_NONE just runs the work item (for the diagnostics dump). */
static void MbQueueEvent(LONG ev)
{
	KIRQL irql;

	if (ev != EV_NONE) {
		if (!g_enabled)
			return;
		InterlockedExchange(&g_pending, ev);
	}
	if (InterlockedCompareExchange(&g_workQueued, 1, 0) != 0)
		return; /* already queued; it will pick this event up */
	KeAcquireSpinLock(&g_actLock, &irql);
	if (g_act && g_act->Work && NT_SUCCESS(IoAcquireRemoveLock(&g_act->RemoveLock, g_act->Work))) {
		IoQueueWorkItem(g_act->Work, MbWork, DelayedWorkQueue, NULL);
	} else {
		InterlockedExchange(&g_workQueued, 0);
	}
	KeReleaseSpinLock(&g_actLock, irql);
}

/* ---- trackpad filter ----------------------------------------------------- */

/* Total pressure of all fingers in a frame of len bytes. */
static LONG MbFramePressure(const UCHAR *buf, ULONG len)
{
	ULONG n = buf[TP_NFINGERS], i;
	LONG sum = 0;

	if (len < TP_FINGERS)
		return 0;
	if (n > (len - TP_FINGERS) / TP_FINGER_SIZE)
		n = (len - TP_FINGERS) / TP_FINGER_SIZE;
	for (i = 0; i < n; i++) {
		const UCHAR *f = buf + TP_FINGERS + i * TP_FINGER_SIZE + TP_PRESSURE;
		SHORT p = (SHORT)(f[0] | (f[1] << 8));

		if (p > 0)
			sum += p;
	}
	return sum;
}

static NTSTATUS MbReadDone(PDEVICE_OBJECT dev, PIRP irp, PVOID ctx)
{
	PUCHAR buf = irp->UserBuffer;
	ULONG len = (ULONG)irp->IoStatus.Information;
	LONG clicked, fw, pressure, thr;

	UNREFERENCED_PARAMETER(dev);
	UNREFERENCED_PARAMETER(ctx);
	if (irp->PendingReturned)
		IoMarkIrpPending(irp);

	if (NT_SUCCESS(irp->IoStatus.Status) && len >= TP_FINGERS &&
	    buf && (LONG_PTR)buf < 0 /* kernel address */ && MmIsAddressValid(buf) &&
	    MmIsAddressValid(buf + len - 1)) {
		InterlockedIncrement(&g_reads);
		fw = buf[TP_CLICKED] ? 1 : 0;
		pressure = MbFramePressure(buf, len);
		if (pressure > g_peakP)
			g_peakP = pressure;
		if (!fw && pressure > 0)
			g_touchP = pressure;

		/* Calibration: what pressure the firmware clicks and lets go at. */
		if (fw && !g_lastFw)
			g_fwPressP[InterlockedIncrement(&g_fwPressN) & 3] = pressure;
		else if (!fw && g_lastFw)
			g_fwRelP[InterlockedIncrement(&g_fwRelN) & 3] = pressure;
		g_lastFw = fw;

		thr = g_clickP;
		if (thr > 0) {
			/* Our own threshold, with hysteresis; overrides the firmware's bits. */
			if (g_ourClicked)
				clicked = pressure * 100 >= thr * g_releasePct;
			else
				clicked = pressure >= thr;
			if (buf[TP_NFINGERS] == 0)
				clicked = 0;
			g_ourClicked = clicked;
			buf[TP_CLICKED] = (UCHAR)clicked;
			buf[TP_CLICKED2] = (UCHAR)clicked;
		} else {
			clicked = fw;
			g_ourClicked = fw;
		}

		if (clicked && pressure > g_curPeak)
			g_curPeak = pressure;
		if (InterlockedExchange(&g_lastClicked, clicked) != clicked) {
			if (clicked) {
				InterlockedIncrement(&g_presses);
				MbQueueEvent(EV_PRESS);
			} else {
				InterlockedIncrement(&g_releases);
				g_lastPressPeak = g_curPeak;
				g_curPeak = 0;
				InterlockedExchange(&g_pressDirty, 1);
				/* Plays the release tick if enabled; either way records the press. */
				MbQueueEvent(g_release && g_enabled ? EV_RELEASE : EV_NONE);
			}
		}
	} else {
		InterlockedIncrement(&g_readsBad);
	}
	if ((g_reads & 0xff) == 1 || (g_readsBad & 0x1ff) == 1) {
		InterlockedExchange(&g_diagQueued, 1);
		MbQueueEvent(EV_NONE);
	}
	return STATUS_CONTINUE_COMPLETION;
}

static NTSTATUS MbInternalIoctl(PDEVICE_OBJECT dev, PIRP irp)
{
	MB_EXT *ext = dev->DeviceExtension;
	PIO_STACK_LOCATION sl = IoGetCurrentIrpStackLocation(irp);

	if (ext->Role == ROLE_TRACKPAD)
		MbCountCode(sl->Parameters.DeviceIoControl.IoControlCode);
	if (ext->Role == ROLE_TRACKPAD &&
	    sl->Parameters.DeviceIoControl.IoControlCode == MB_IOCTL_HID_READ_REPORT) {
		IoCopyCurrentIrpStackLocationToNext(irp);
		IoSetCompletionRoutine(irp, MbReadDone, NULL, TRUE, TRUE, TRUE);
		return IoCallDriver(ext->Lower, irp);
	}
	IoSkipCurrentIrpStackLocation(irp);
	return IoCallDriver(ext->Lower, irp);
}

/* ---- PnP / power plumbing ------------------------------------------------ */

static NTSTATUS MbPassDown(PDEVICE_OBJECT dev, PIRP irp)
{
	IoSkipCurrentIrpStackLocation(irp);
	return IoCallDriver(((MB_EXT *)dev->DeviceExtension)->Lower, irp);
}

static NTSTATUS MbPower(PDEVICE_OBJECT dev, PIRP irp)
{
	PIO_STACK_LOCATION sl = IoGetCurrentIrpStackLocation(irp);

	/* Back to full power (e.g. after sleep): re-send host mode before the next click. */
	if (((MB_EXT *)dev->DeviceExtension)->Role == ROLE_ACTUATOR && sl->MinorFunction == IRP_MN_SET_POWER &&
	    sl->Parameters.Power.Type == DevicePowerState && sl->Parameters.Power.State.DeviceState == PowerDeviceD0)
		g_lastMode = 0;
	PoStartNextPowerIrp(irp);
	IoSkipCurrentIrpStackLocation(irp);
	return PoCallDriver(((MB_EXT *)dev->DeviceExtension)->Lower, irp);
}

static void MbActuatorStarted(MB_EXT *ext)
{
	KIRQL irql;

	MbLoadConfig();

	MbSetHostMode(ext->Lower);
	if (g_test)
		MbPlay(ext->Lower, EV_PRESS);

	KeAcquireSpinLock(&g_actLock, &irql);
	g_act = ext;
	KeReleaseSpinLock(&g_actLock, irql);
	MbRecord(L"actuator_started", 1);
}

static void MbActuatorGone(MB_EXT *ext)
{
	KIRQL irql;

	KeAcquireSpinLock(&g_actLock, &irql);
	if (g_act == ext)
		g_act = NULL;
	KeReleaseSpinLock(&g_actLock, irql);
}

static NTSTATUS MbPnp(PDEVICE_OBJECT dev, PIRP irp)
{
	MB_EXT *ext = dev->DeviceExtension;
	PIO_STACK_LOCATION sl = IoGetCurrentIrpStackLocation(irp);
	PDEVICE_OBJECT lower = ext->Lower;
	NTSTATUS st;

	st = IoAcquireRemoveLock(&ext->RemoveLock, irp);
	if (!NT_SUCCESS(st)) {
		irp->IoStatus.Status = st;
		IoCompleteRequest(irp, IO_NO_INCREMENT);
		return st;
	}

	if (ext->Role == ROLE_TRACKPAD) {
		/* A filter: never change anything, just follow the stack. */
		if (sl->MinorFunction == IRP_MN_REMOVE_DEVICE) {
			IoSkipCurrentIrpStackLocation(irp);
			st = IoCallDriver(lower, irp);
			IoReleaseRemoveLockAndWait(&ext->RemoveLock, irp);
			IoDetachDevice(lower);
			IoDeleteDevice(dev);
			return st;
		}
		IoSkipCurrentIrpStackLocation(irp);
		st = IoCallDriver(lower, irp);
		IoReleaseRemoveLock(&ext->RemoveLock, irp);
		return st;
	}

	switch (sl->MinorFunction) {
	case IRP_MN_START_DEVICE:
		st = IoForwardIrpSynchronously(lower, irp) ? irp->IoStatus.Status : STATUS_UNSUCCESSFUL;
		if (NT_SUCCESS(st))
			MbActuatorStarted(ext);
		irp->IoStatus.Status = st;
		IoCompleteRequest(irp, IO_NO_INCREMENT);
		IoReleaseRemoveLock(&ext->RemoveLock, irp);
		return st;
	case IRP_MN_REMOVE_DEVICE:
		MbActuatorGone(ext);
		irp->IoStatus.Status = STATUS_SUCCESS;
		IoSkipCurrentIrpStackLocation(irp);
		st = IoCallDriver(lower, irp);
		IoReleaseRemoveLockAndWait(&ext->RemoveLock, irp);
		if (ext->Work)
			IoFreeWorkItem(ext->Work);
		IoDetachDevice(lower);
		IoDeleteDevice(dev);
		return st;
	case IRP_MN_SURPRISE_REMOVAL:
	case IRP_MN_STOP_DEVICE:
		MbActuatorGone(ext);
		irp->IoStatus.Status = STATUS_SUCCESS;
		break;
	case IRP_MN_QUERY_STOP_DEVICE:
	case IRP_MN_CANCEL_STOP_DEVICE:
	case IRP_MN_QUERY_REMOVE_DEVICE:
	case IRP_MN_CANCEL_REMOVE_DEVICE:
		irp->IoStatus.Status = STATUS_SUCCESS;
		break;
	default:
		break;
	}
	IoSkipCurrentIrpStackLocation(irp);
	st = IoCallDriver(lower, irp);
	IoReleaseRemoveLock(&ext->RemoveLock, irp);
	return st;
}

/* Which interface is this PDO? Look for "&MI_03" or "&MI_02" in its hardware IDs. */
static ULONG MbRoleOf(PDEVICE_OBJECT pdo)
{
	WCHAR ids[512];
	ULONG len = 0, i;

	RtlZeroMemory(ids, sizeof(ids));
	if (!NT_SUCCESS(IoGetDeviceProperty(pdo, DevicePropertyHardwareID, sizeof(ids) - 4, ids, &len)))
		return 0;
	for (i = 0; i + 5 < ARRAYSIZE(ids) && (ids[i] || ids[i + 1]); i++) {
		if ((ids[i] == L'M' || ids[i] == L'm') && (ids[i + 1] == L'I' || ids[i + 1] == L'i') &&
		    ids[i + 2] == L'_' && ids[i + 3] == L'0') {
			if (ids[i + 4] == L'3')
				return ROLE_ACTUATOR;
			if (ids[i + 4] == L'2')
				return ROLE_TRACKPAD;
		}
	}
	return 0;
}

static NTSTATUS MbAddDevice(PDRIVER_OBJECT drv, PDEVICE_OBJECT pdo)
{
	ULONG role = MbRoleOf(pdo);
	PDEVICE_OBJECT dev;
	MB_EXT *ext;
	NTSTATUS st;

	if (!role)
		return STATUS_SUCCESS; /* not ours: stay out of the stack */

	st = IoCreateDevice(drv, sizeof(MB_EXT), NULL,
			    role == ROLE_TRACKPAD ? pdo->DeviceType : FILE_DEVICE_UNKNOWN,
			    FILE_DEVICE_SECURE_OPEN, FALSE, &dev);
	if (!NT_SUCCESS(st))
		return st;
	ext = dev->DeviceExtension;
	RtlZeroMemory(ext, sizeof(*ext));
	ext->Role = role;
	ext->Self = dev;
	IoInitializeRemoveLock(&ext->RemoveLock, MB_TAG, 0, 0);
	ext->Lower = IoAttachDeviceToDeviceStack(dev, pdo);
	if (!ext->Lower) {
		IoDeleteDevice(dev);
		return STATUS_NO_SUCH_DEVICE;
	}
	dev->Flags |= ext->Lower->Flags & (DO_BUFFERED_IO | DO_DIRECT_IO | DO_POWER_PAGABLE);
	dev->Characteristics |= ext->Lower->Characteristics & FILE_DEVICE_SECURE_OPEN;
	if (role == ROLE_ACTUATOR)
		ext->Work = IoAllocateWorkItem(dev);
	dev->Flags &= ~DO_DEVICE_INITIALIZING;
	MbRecord(role == ROLE_ACTUATOR ? L"added_actuator" : L"added_trackpad", 1);
	return STATUS_SUCCESS;
}

static VOID MbUnload(PDRIVER_OBJECT drv)
{
	UNREFERENCED_PARAMETER(drv);
}

NTSTATUS DriverEntry(PDRIVER_OBJECT drv, PUNICODE_STRING reg)
{
	ULONG i;

	g_regPath.Buffer = g_regBuf;
	g_regPath.MaximumLength = sizeof(g_regBuf);
	RtlCopyUnicodeString(&g_regPath, reg);
	KeInitializeSpinLock(&g_actLock);

	for (i = 0; i <= IRP_MJ_MAXIMUM_FUNCTION; i++)
		drv->MajorFunction[i] = MbPassDown;
	drv->MajorFunction[IRP_MJ_PNP] = MbPnp;
	drv->MajorFunction[IRP_MJ_POWER] = MbPower;
	drv->MajorFunction[IRP_MJ_INTERNAL_DEVICE_CONTROL] = MbInternalIoctl;
	drv->DriverExtension->AddDevice = MbAddDevice;
	drv->DriverUnload = MbUnload;
	return STATUS_SUCCESS;
}
