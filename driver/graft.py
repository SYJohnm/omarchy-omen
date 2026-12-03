import sys
src = "/usr/src/hp-wmi-patched-1.5.2/hp-wmi.c"
dst = sys.argv[1]
c = open(src).read()

inc_old = "#include <linux/input.h>\n"
inc_new = "#include <linux/input.h>\n#include <linux/leds.h>\n"
assert c.count(inc_old) == 1, "include anchor"
c = c.replace(inc_old, inc_new)

cmd_old = "\tHPWMI_GM    = 0x20008,\n};"
cmd_new = "\tHPWMI_GM    = 0x20008,\n\tHPWMI_FOURZONE = 0x20009,\n};"
assert c.count(cmd_old) == 1, "command enum anchor"
c = c.replace(cmd_old, cmd_new)

FOURZONE = r'''
/*
 * OMEN four-zone keyboard backlight.
 *
 * COLOR_GET (0x02) reads a 128-byte table with R,G,B per zone from byte 25,
 * but COLOR_SET (0x03) on that table is accepted and silently ignored by this
 * board. Windows does not use it: OMENLighting.sys writes every zone in one
 * commandtype 0x0B call with a different layout, recovered by disassembling
 * it (zone count at byte 6, colours from byte 7).
 */

#define FOURZONE_COUNT		4
#define FOURZONE_OFFSET		25
#define FOURZONE_TABLE_SIZE	128
#define FOURZONE_MAX_BRIGHTNESS	100
#define FOURZONE_LIGHTING_ON	0xE4
#define FOURZONE_LIGHTING_OFF	0x64

enum hp_wmi_fourzone_commandtype {
	HPWMI_FOURZONE_COLOR_GET  = 0x02,
	HPWMI_FOURZONE_COLOR_SET  = 0x03,
	HPWMI_FOURZONE_BRIGHT_GET = 0x04,
	HPWMI_FOURZONE_BRIGHT_SET = 0x05,
	HPWMI_FOURZONE_EFFECT     = 0x07,
	HPWMI_FOURZONE_COLOR_WRITE = 0x0B,
};

/*
 * 0x0B carries all four zones at once and nothing reads them back, so the
 * driver keeps the current set and resends it whole on every change.
 */
/*
 * shortcut: the cache drifts if the firmware changes the colours behind our
 * back (Fn+Space cycles its own modes), upgrade when a readback for 0x0B is
 * found. 0x02 reads a stale mirror, not what 0x0B wrote.
 */
static u8 fourzone_cache[FOURZONE_COUNT][3];
static u8 fourzone_bright = FOURZONE_MAX_BRIGHTNESS;

static int fourzone_commit(void)
{
	u8 data[FOURZONE_TABLE_SIZE] = { 0 };
	int i, j, ret;

	data[0] = 0x01;
	data[3] = 0xFF;
	data[6] = FOURZONE_COUNT;
	/* No hardware brightness level exists, so dim by scaling the colours. */
	for (i = 0; i < FOURZONE_COUNT; i++)
		for (j = 0; j < 3; j++)
			data[7 + i * 3 + j] = fourzone_cache[i][j] *
					      fourzone_bright /
					      FOURZONE_MAX_BRIGHTNESS;

	ret = hp_wmi_perform_query(HPWMI_FOURZONE_COLOR_WRITE, HPWMI_FOURZONE,
				   data, sizeof(data), sizeof(data));
	return ret ? (ret < 0 ? ret : -EIO) : 0;
}

/*
 * Seed from the table the EC does report, so writing one zone does not blank
 * the other three. A read takes no input: handing the EC uninitialised stack
 * makes it answer with a polluted header.
 */
static int fourzone_seed(void)
{
	u8 state[FOURZONE_TABLE_SIZE] = { 0 };
	int i, j, ret;

	ret = hp_wmi_perform_query(HPWMI_FOURZONE_COLOR_GET, HPWMI_FOURZONE,
				   state, zero_if_sup(state), sizeof(state));
	if (ret)
		return ret < 0 ? ret : -EIO;

	for (i = 0; i < FOURZONE_COUNT; i++)
		memcpy(fourzone_cache[i], state + FOURZONE_OFFSET + i * 3, 3);

	/*
	 * The 0x02 mirror reads back all zeros once 0x0B has written, so an
	 * all-black seed means "unknown", not "off". Without this the first
	 * brightness change after a module reload commits black and blanks the
	 * keyboard.
	 */
	for (i = 0; i < FOURZONE_COUNT; i++)
		for (j = 0; j < 3; j++)
			if (fourzone_cache[i][j])
				return 0;

	memset(fourzone_cache, 0xFF, sizeof(fourzone_cache));
	return 0;
}

static int fourzone_rgb(u8 zone, u8 *rgb, bool write)
{
	if (!write) {
		memcpy(rgb, fourzone_cache[zone], 3);
		return 0;
	}

	memcpy(fourzone_cache[zone], rgb, 3);
	return fourzone_commit();
}

/* RRGGBB hex in, RRGGBB hex out, so a read round-trips through a write. */
#define FOURZONE_ZONE_ATTR(idx)						\
static ssize_t zone0##idx##_show(struct device *dev,			\
				 struct device_attribute *attr,		\
				 char *buf)				\
{									\
	u8 rgb[3];							\
	int ret = fourzone_rgb(idx, rgb, false);			\
									\
	if (ret)							\
		return ret;						\
	return sysfs_emit(buf, "%02X%02X%02X\n", rgb[0], rgb[1], rgb[2]);\
}									\
static ssize_t zone0##idx##_store(struct device *dev,			\
				  struct device_attribute *attr,		\
				  const char *buf, size_t count)	\
{									\
	u8 rgb[3];							\
	u32 val;							\
	int ret = kstrtou32(buf, 16, &val);				\
									\
	if (ret)							\
		return ret;						\
	if (val > 0xFFFFFF)						\
		return -EINVAL;						\
	rgb[0] = val >> 16;						\
	rgb[1] = val >> 8;						\
	rgb[2] = val;							\
	ret = fourzone_rgb(idx, rgb, true);				\
	return ret ? ret : count;					\
}									\
static DEVICE_ATTR_RW(zone0##idx)

FOURZONE_ZONE_ATTR(0);
FOURZONE_ZONE_ATTR(1);
FOURZONE_ZONE_ATTR(2);
FOURZONE_ZONE_ATTR(3);

static int fourzone_lighting_get(void)
{
	u8 state[4] = { 0 };
	int ret;

	ret = hp_wmi_perform_query(HPWMI_FOURZONE_BRIGHT_GET, HPWMI_FOURZONE,
				   state, zero_if_sup(state), sizeof(state));
	if (ret)
		return ret < 0 ? ret : -EIO;

	return state[0];
}

/*
 * Raw level, not a bool: the EC reports FOURZONE_LIGHTING_ON when lit but
 * ignores FOURZONE_LIGHTING_OFF on this board, while a 0 does blank it, so the
 * write scale is not HP's documented on/off pair and userspace picks the byte.
 */
static int fourzone_lighting_set(u8 level)
{
	u8 state[4] = { level, 0, 0, 0 };
	int ret;

	ret = hp_wmi_perform_query(HPWMI_FOURZONE_BRIGHT_SET, HPWMI_FOURZONE,
				   state, sizeof(state), 0);
	return ret ? (ret < 0 ? ret : -EIO) : 0;
}

static ssize_t lighting_show(struct device *dev, struct device_attribute *attr,
			     char *buf)
{
	int ret = fourzone_lighting_get();

	if (ret < 0)
		return ret;
	return sysfs_emit(buf, "%u\n", ret);
}

static ssize_t lighting_store(struct device *dev, struct device_attribute *attr,
			      const char *buf, size_t count)
{
	u8 level;
	int ret = kstrtou8(buf, 0, &level);

	if (ret)
		return ret;
	ret = fourzone_lighting_set(level);
	return ret ? ret : count;
}
static DEVICE_ATTR_RW(lighting);

static struct attribute *fourzone_attrs[] = {
	&dev_attr_zone00.attr,
	&dev_attr_zone01.attr,
	&dev_attr_zone02.attr,
	&dev_attr_zone03.attr,
	&dev_attr_lighting.attr,
	NULL
};

static const struct attribute_group fourzone_group = {
	.name  = "rgb_zones",
	.attrs = fourzone_attrs,
};

static int fourzone_led_set(struct led_classdev *led,
			    enum led_brightness brightness)
{
	fourzone_bright = brightness;
	return fourzone_commit();
}

static struct led_classdev fourzone_led = {
	.name			 = "hp::kbd_backlight",
	.max_brightness		 = FOURZONE_MAX_BRIGHTNESS,
	.brightness_set_blocking = fourzone_led_set,
	.flags			 = LED_CORE_SUSPENDRESUME,
};

/*
 * Only expose rgb_zones when the EC actually answers, so models without a
 * four-zone keyboard do not get sysfs files that always return an error.
 */
static int __init fourzone_setup(struct platform_device *device)
{
	int err;

	if (fourzone_seed())
		return 0;

	err = sysfs_create_group(&device->dev.kobj, &fourzone_group);
	if (err)
		return err;

	/*
	 * Omarchy, logind and upower all drive the keyboard backlight through
	 * a standard LED class device, so register one rather than inventing
	 * another interface for brightness.
	 */
	fourzone_led.brightness = fourzone_bright;
	return devm_led_classdev_register(&device->dev, &fourzone_led);
}

static int hp_wmi_hwmon_init(void);
'''

fwd = "static int hp_wmi_hwmon_init(void);\n"
assert c.count(fwd) == 1, "hwmon fwd decl anchor"
c = c.replace(fwd, FOURZONE.lstrip("\n"))

setup_old = """	err = thermal_profile_setup(device);
	if (err < 0)
		pr_warn("Failed to set up thermal profile (%d), fan control still available\\n", err);

	return 0;
}"""
setup_new = """	err = thermal_profile_setup(device);
	if (err < 0)
		pr_warn("Failed to set up thermal profile (%d), fan control still available\\n", err);

	err = fourzone_setup(device);
	if (err < 0)
		pr_warn("Failed to set up four-zone keyboard backlight (%d)\\n", err);

	return 0;
}"""
assert c.count(setup_old) == 1, "bios_setup anchor"
c = c.replace(setup_old, setup_new)

open(dst, "w").write(c)
print("written", dst)
