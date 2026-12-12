# GlassineOS images: published channels

This branch is what GitHub Pages serves at https://glassineos.github.io/images/. It holds the signed
channel files, one pair per target and channel name:

    channel/<target>/<channel>/channel.json
    channel/<target>/<channel>/channel.json.minisig

Only the `channel-publish` job of GlassineOS/images (scripts/channel-publish, environment `channel`) writes
here. Every commit adds one signed pair. Nothing else lives on this branch.
