// SPDX-License-Identifier: GPL-2.0-only
/* Read-only Exynos secure RPMB transport for the guarded SM-T510 boot. */
#include <linux/arm-smccc.h>
#include <linux/dma-mapping.h>
#include <linux/interrupt.h>
#include <linux/irq.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/rpmb.h>
#include <linux/slab.h>
#ifdef SMT510_SRPMB_COUNT
#include <linux/ktime.h>
#include <linux/workqueue.h>
#endif

#define SMC_SRPMB_WSM		0x82003811
#define SRPMB_MAX_DATA		(32 * 1024)
#define SRPMB_GET_COUNTER	1
#define SRPMB_READ_DATA		3
#define SRPMB_IN_PROGRESS	0xdcdc
#define SRPMB_COMPLETE		0xbaba
#define SRPMB_COUNTER_FAILED	0x603
#define SRPMB_READ_FAILED	0x60a
#define SRPMB_INVALID		0x60b

struct srpmb_mailbox {
	u32 command;
	u32 status;
	u32 type;
	u32 data_len;
	u32 in_len;
	u32 out_len;
	u8 data[];
};

struct smt510_srpmb {
	struct srpmb_mailbox *mailbox;
	struct rpmb_dev *rpmb;
	struct device *dev;
	u8 *response;
#ifdef SMT510_SRPMB_COUNT
	struct delayed_work report;
	atomic64_t last_irq_ns;
	atomic_t interrupts;
	atomic_t reads;
	atomic_t counter_reads;
	atomic_t denied;
	atomic_t completed;
#endif
};

#ifdef SMT510_SRPMB_COUNT
static void smt510_srpmb_report(struct work_struct *work)
{
	struct smt510_srpmb *ctx =
		container_of(to_delayed_work(work), struct smt510_srpmb, report);

	dev_info(ctx->dev,
		 "RPMB totals: irqs=%d reads=%d counter_reads=%d denied=%d completed=%d last_irq_ns=%lld\n",
		 atomic_read(&ctx->interrupts), atomic_read(&ctx->reads),
		 atomic_read(&ctx->counter_reads), atomic_read(&ctx->denied),
		 atomic_read(&ctx->completed), atomic64_read(&ctx->last_irq_ns));
}

static void smt510_srpmb_cancel_report(void *data)
{
	struct smt510_srpmb *ctx = data;

	cancel_delayed_work_sync(&ctx->report);
}
#endif

static int match_emmc_rpmb(struct device *dev, const void *unused)
{
	struct rpmb_dev *rpmb = to_rpmb_dev(dev);

	return rpmb->descr.type == RPMB_TYPE_EMMC &&
	       !strcmp(dev_name(dev->parent), "mmcblk0rpmb");
}

static irqreturn_t smt510_srpmb_irq(int irq, void *data)
{
	struct smt510_srpmb *ctx = data;

#ifdef SMT510_SRPMB_COUNT
	atomic64_set(&ctx->last_irq_ns, ktime_get_ns());
	atomic_inc(&ctx->interrupts);
	schedule_delayed_work(&ctx->report, msecs_to_jiffies(200));
#endif
	dev_info_ratelimited(ctx->dev, "RPMB IRQ %d arrived on CPU %u\n",
			     irq, raw_smp_processor_id());
	return IRQ_WAKE_THREAD;
}

static irqreturn_t smt510_srpmb_thread(int irq, void *data)
{
	struct smt510_srpmb *ctx = data;
	struct srpmb_mailbox *mailbox = ctx->mailbox;
	struct rpmb_frame frame;
	u32 type, size, status = SRPMB_INVALID;
	u16 request;
	int ret;

	dma_rmb();
	type = READ_ONCE(mailbox->type);
	size = READ_ONCE(mailbox->data_len);
	dev_info_ratelimited(ctx->dev, "RPMB handler: type %u, size %u\n", type, size);
	WRITE_ONCE(mailbox->status, SRPMB_IN_PROGRESS);
	switch (type) {
	case SRPMB_GET_COUNTER:
#ifdef SMT510_SRPMB_COUNT
		atomic_inc(&ctx->counter_reads);
#endif
		size = sizeof(frame);
		request = RPMB_GET_WRITE_COUNTER;
		status = SRPMB_COUNTER_FAILED;
		break;
	case SRPMB_READ_DATA:
#ifdef SMT510_SRPMB_COUNT
		atomic_inc(&ctx->reads);
#endif
		if (!size || size > SRPMB_MAX_DATA || size % sizeof(frame))
			goto out;
		request = RPMB_READ_DATA;
		status = SRPMB_READ_FAILED;
		break;
	default:
		/* Includes every persistent write and key provisioning request. */
		dev_info_ratelimited(ctx->dev, "guard denied secure RPMB operation %u\n", type);
		goto out;
	}

	/* Validate the local snapshot before passing anything to the MMC core. */
	memcpy(&frame, mailbox->data, sizeof(frame));
	if (be16_to_cpu(frame.req_resp) != request)
		goto out;
	if (type == SRPMB_READ_DATA)
		frame.block_count = 0;
	memset(ctx->response, 0, size);
	dev_info_ratelimited(ctx->dev, "RPMB submitting read type %u to MMC\n", type);
	ret = rpmb_route_frames(ctx->rpmb, (u8 *)&frame, sizeof(frame), ctx->response, size);
	dev_info_ratelimited(ctx->dev, "secure RPMB read operation %u returned %d\n", type, ret);
	if (!ret) {
		memcpy(mailbox->data, ctx->response, size);
		status = SRPMB_COMPLETE;
	}
out:
#ifdef SMT510_SRPMB_COUNT
	if (status == SRPMB_COMPLETE)
		atomic_inc(&ctx->completed);
	else if (status == SRPMB_INVALID)
		atomic_inc(&ctx->denied);
	schedule_delayed_work(&ctx->report, msecs_to_jiffies(200));
#endif
	dma_wmb();
	WRITE_ONCE(mailbox->status, status);
	dev_info_ratelimited(ctx->dev, "RPMB mailbox status %#x published\n", status);
	return IRQ_HANDLED;
}

static void put_emmc_rpmb(void *data)
{
	rpmb_dev_put(data);
}

static int smt510_srpmb_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct smt510_srpmb *ctx;
	struct arm_smccc_res result;
	struct irq_data *irq_data;
	dma_addr_t address;
	int irq, ret;

	ctx = devm_kzalloc(dev, sizeof(*ctx), GFP_KERNEL);
	if (!ctx)
		return -ENOMEM;
	ctx->dev = dev;
	ctx->rpmb = rpmb_dev_find_device(NULL, NULL, match_emmc_rpmb);
	if (!ctx->rpmb)
		return dev_err_probe(dev, -EPROBE_DEFER, "waiting for board eMMC RPMB\n");
	ret = devm_add_action_or_reset(dev, put_emmc_rpmb, ctx->rpmb);
	if (ret)
		return ret;
	ctx->response = devm_kmalloc(dev, SRPMB_MAX_DATA, GFP_KERNEL);
	if (!ctx->response)
		return -ENOMEM;
	ret = dma_set_mask_and_coherent(dev, DMA_BIT_MASK(32));
	if (ret)
		return ret;
	ctx->mailbox = dmam_alloc_coherent(dev, sizeof(*ctx->mailbox) + SRPMB_MAX_DATA,
					   &address, GFP_KERNEL);
	if (!ctx->mailbox)
		return -ENOMEM;
	irq = platform_get_irq(pdev, 0);
	if (irq < 0)
		return irq;
	irq_data = irq_get_irq_data(irq);
	if (!irq_data)
		return -EINVAL;
#ifdef SMT510_SRPMB_COUNT
	INIT_DELAYED_WORK(&ctx->report, smt510_srpmb_report);
	ret = devm_add_action_or_reset(dev, smt510_srpmb_cancel_report, ctx);
	if (ret)
		return ret;
#endif
	ret = devm_request_threaded_irq(dev, irq, smt510_srpmb_irq, smt510_srpmb_thread,
				       IRQF_ONESHOT, dev_name(dev), ctx);
	if (ret)
		return ret;
	arm_smccc_smc(SMC_SRPMB_WSM, address, irqd_to_hwirq(irq_data),
		      0, 0, 0, 0, 0, &result);
	if (result.a0)
		return dev_err_probe(dev, -EIO, "secure RPMB mailbox registration failed: %#lx\n",
				     result.a0);
	dev_info(dev, "secure RPMB mailbox registered with authenticated reads only\n");
	return 0;
}

static const struct of_device_id smt510_srpmb_match[] = {
	{ .compatible = "samsung,mmc-srpmb" },
	{}
};

static struct platform_driver smt510_srpmb_driver = {
	.probe = smt510_srpmb_probe,
	.driver = {
		.name = "smt510-srpmb-readonly",
		.of_match_table = smt510_srpmb_match,
		.suppress_bind_attrs = true,
	},
};
builtin_platform_driver(smt510_srpmb_driver);
