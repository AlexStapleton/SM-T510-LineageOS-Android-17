// SPDX-License-Identifier: GPL-2.0-only
/* SM-T510 revision 4. Observe the existing sink configuration without writes. */
#include <linux/i2c.h>
#include <linux/module.h>
#include <linux/power_supply.h>
#include <linux/workqueue.h>

struct t510_input {
	struct i2c_client *client;
	struct power_supply *usb;
	struct delayed_work poll;
	int last_online;
	unsigned int ticks;
};

/* Only count input states accepted by the reference sink. A programmed
 * charge mode can survive unplug. The limit is neither the negotiated
 * current nor an ammeter reading.
 */
static int t510_online(int status, int input, int control)
{
	if (status < 0 || input < 0 || control < 0)
		return -ENODATA;
	if (!(status & 0x80) || (control & 7) == 4)
		return 0;
	return (input & 0x70) == 0x30 || (input & 0x70) == 0x50;
}

static int t510_limit(int reg)
{
	return reg < 0 ? -ENODATA : 100000 + 50000 * (reg & 0x3f);
}

static int t510_read(struct i2c_client *client, int *status, int *input, int *control)
{
	int end;

	*status = i2c_smbus_read_byte_data(client, 0x08);
	*input = i2c_smbus_read_byte_data(client, 0x09);
	*control = i2c_smbus_read_byte_data(client, 0x0e);
	end = i2c_smbus_read_byte_data(client, 0x08);
	if (end < 0 || *status < 0 || ((end ^ *status) & 0x80))
		return -ENODATA;
	return t510_online(*status, *input, *control);
}

static int t510_get(struct power_supply *psy, enum power_supply_property prop,
		    union power_supply_propval *val)
{
	struct t510_input *in = power_supply_get_drvdata(psy);
	int status, input, control, n;

	switch (prop) {
	case POWER_SUPPLY_PROP_ONLINE:
		n = t510_read(in->client, &status, &input, &control);
		break;
	case POWER_SUPPLY_PROP_INPUT_CURRENT_LIMIT:
		n = t510_limit(i2c_smbus_read_byte_data(in->client, 0x10));
		break;
	default:
		return -EINVAL;
	}
	if (n < 0)
		return n;
	val->intval = n;
	return 0;
}

static const enum power_supply_property t510_props[] = {
	POWER_SUPPLY_PROP_ONLINE, POWER_SUPPLY_PROP_INPUT_CURRENT_LIMIT,
};

static const struct power_supply_desc t510_usb = {
	.name = "usb",
	.type = POWER_SUPPLY_TYPE_USB,
	.properties = t510_props,
	.num_properties = ARRAY_SIZE(t510_props),
	.get_property = t510_get,
};

static void t510_poll(struct work_struct *work)
{
	struct t510_input *in = container_of(to_delayed_work(work), struct t510_input, poll);
	struct i2c_client *c = in->client;
	struct power_supply *pack;
	union power_supply_propval ua, uv, temp, soc;
	int status, input, control, online, limit, event, watchdog;
	bool changed;

	online = t510_read(c, &status, &input, &control);
	changed = in->last_online != online;
	in->last_online = online;
	if (changed)
		power_supply_changed(in->usb);
	if (changed || !(in->ticks % 5)) {
		limit = t510_limit(i2c_smbus_read_byte_data(c, 0x10));
		event = i2c_smbus_read_byte_data(c, 0x0b);
		watchdog = i2c_smbus_read_byte_data(c, 0x1a);
		pack = power_supply_get_by_name("battery");
		if (!pack || power_supply_get_property(pack, POWER_SUPPLY_PROP_CURRENT_NOW, &ua) ||
		    power_supply_get_property(pack, POWER_SUPPLY_PROP_VOLTAGE_NOW, &uv) ||
		    power_supply_get_property(pack, POWER_SUPPLY_PROP_CAPACITY, &soc) ||
		    power_supply_get_property(pack, POWER_SUPPLY_PROP_TEMP, &temp)) {
			dev_warn_ratelimited(&c->dev, "T510_INPUT online=%d pack_sample=unavailable\n", online);
		} else {
			dev_info(&c->dev,
				 "T510_INPUT online=%d status=%d input=%d ctrl=%d event=%d watchdog=%d limit_uA=%d net_uA=%d pack_uV=%d soc=%d deciC=%d\n",
				 online, status, input, control, event, watchdog,
				 limit, ua.intval, uv.intval, soc.intval, temp.intval);
		}
		if (pack)
			power_supply_put(pack);
	}
	in->ticks++;
	queue_delayed_work(system_freezable_wq, &in->poll, HZ);
}

static int t510_probe(struct i2c_client *c)
{
	struct power_supply_config cfg = {};
	struct t510_input *in;
	int id;

	if (c->addr != 0x3d || !i2c_check_functionality(c->adapter, I2C_FUNC_SMBUS_READ_BYTE_DATA))
		return -ENODEV;
	id = i2c_smbus_read_byte_data(c, 0x73);
	if (id < 0 || (id & 15) != 4)
		return dev_err_probe(&c->dev, id < 0 ? id : -ENODEV, "unsupported PMIC\n");
	in = devm_kzalloc(&c->dev, sizeof(*in), GFP_KERNEL);
	if (!in)
		return -ENOMEM;
	in->client = c;
	in->last_online = -1;
	cfg.drv_data = in;
	cfg.fwnode = dev_fwnode(&c->dev);
	in->usb = devm_power_supply_register(&c->dev, &t510_usb, &cfg);
	if (IS_ERR(in->usb))
		return PTR_ERR(in->usb);
	i2c_set_clientdata(c, in);
	INIT_DELAYED_WORK(&in->poll, t510_poll);
	queue_delayed_work(system_freezable_wq, &in->poll, 0);
	return 0;
}

static void t510_remove(struct i2c_client *c)
{
	struct t510_input *in = i2c_get_clientdata(c);

	cancel_delayed_work_sync(&in->poll);
}

static const struct of_device_id t510_ids[] = {
	{ .compatible = "samsung,s2mu005-t510-input" }, {}
};
MODULE_DEVICE_TABLE(of, t510_ids);

static struct i2c_driver t510_driver = {
	.driver = { .name = "t510-input", .of_match_table = t510_ids },
	.probe = t510_probe,
	.remove = t510_remove,
};
module_i2c_driver(t510_driver);
MODULE_LICENSE("GPL");
