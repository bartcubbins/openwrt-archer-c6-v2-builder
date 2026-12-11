# openwrt-archer-c6-v2-builder

Builds OpenWrt (openwrt-25.12) for TP-Link Archer C6 v2 with the custom feed.

```
./builder.sh            # build, images in out/
./builder.sh -j8 -c     # 8 jobs, make clean first
./builder.sh --release  # also publish a GitHub release (gh CLI)
```

Overrides via environment: `REPO_SRC`, `RELEASE`, `CUSTOM_FEED`, `CUSTOM_FEED_BRANCH`, `DEVICE`, `SRC_DIR`, `OUT_DIR`.
