# Changelog

## [2.3.0](https://github.com/raiseCatError/meowdisplay/compare/v2.2.0...v2.3.0) (2026-12-17)

**MeowDisplay 2.3** for Mac, iPhone and iPad, and the receiver-only Mac Receiver.

- **Built-In Tailscale** (optional, off by default): MeowDisplay can join your tailnet as a device of
  its own, without the Tailscale app. Turn on Use Built-In Tailscale in Settings ▸ Remote Access.
  Only MeowDisplay's own connections use it. On a Mac it needs macOS 13 or later.
- **Connect without an address**: with Built-In Tailscale on both devices, Connect on Home checks
  your paired Mac's identity before using its built-in route. Your Macs in Remote Access shows
  whether each Mac is ready. Network details stay hidden until you choose Show Network Details.
- **Steadier remote video** on slow remote connections (2.3 on both devices).
- **Liquid Glass** (iPhone and iPad, iOS or iPadOS 26 or later, optional): Classic stays the default.
- **Restart MeowDisplay** (Mac), next to Quit.
- **Experimental settings** (Mac, Settings ▸ Streaming): Sharpen Still Screens and Keep Remote
  Connections Ready, both off by default.
- **Fixes**: a Built-In Tailscale connection attempt gives up after 10 seconds instead of hanging;
  the Mac Receiver frees its video decoder when a session ends; when its video encoder falls behind,
  the Mac moves on to the newest display frame instead of working through a backlog of late ones.

Downloads: `MeowDisplay.dmg` (macOS 14 or later) and `MeowDisplayReceiver.dmg` (macOS 12 or later).
iPhone and iPad: update from the App Store. MeowDisplay 2.0 for Android works with Mac 2.3 as before.
The debug, CI and release entries below are development changes and don't change the apps.


### Features

* **debug:** a remote route policy knocks over the tunnel without the local head start ([bc45bcf](https://github.com/raiseCatError/meowdisplay/commit/bc45bcf272e3da5812831393e976c4f2bee07d5c))
* **debug:** test route policy that forces local, remote, built-in or app Tailscale paths ([d11c46f](https://github.com/raiseCatError/meowdisplay/commit/d11c46f5fee8c6300b529daa5fc1127bd883644b))
* **ios:** add Liquid Glass and Classic appearances ([c7643cf](https://github.com/raiseCatError/meowdisplay/commit/c7643cf1ac3ef7780867745c4d32c5607e123578))
* **ios:** add native Liquid Glass and Classic appearances ([ed3e352](https://github.com/raiseCatError/meowdisplay/commit/ed3e3524c841bf888cc280addc50fa13ce5266e6))
* **ios:** Liquid Glass Home gives each Mac its own card ([19c208c](https://github.com/raiseCatError/meowdisplay/commit/19c208c8bb538a2471e6b8bfa570c59a7a594672))
* **ios:** Liquid Glass is opt-in; Home actions use the system glass button styles ([39d674e](https://github.com/raiseCatError/meowdisplay/commit/39d674e7ca164a5a7064b473b083ada344e8d8af))
* **ios:** Liquid Glass reaches the iPad controls, the Demo's chips and Home's Demo button ([c11b5e0](https://github.com/raiseCatError/meowdisplay/commit/c11b5e00e26468e241d6cdb93e256d736a43fdab))
* **ios:** one glass surface for the session chrome ([1af5042](https://github.com/raiseCatError/meowdisplay/commit/1af50421f248801901e4ece8b9d7b1352a3131be))
* **mac:** add Experimental streaming settings with Sharpen Still Screens ([16c1128](https://github.com/raiseCatError/meowdisplay/commit/16c11286d6e27d17f27f6e3fe6d6af77a47f304f))
* **mac:** add Keep Remote Connections Ready to Experimental settings ([26a6090](https://github.com/raiseCatError/meowdisplay/commit/26a6090def5ac8f3b181d9b4d727432274ca92a8))
* **mac:** add Restart MeowDisplay beside Quit ([50a19e7](https://github.com/raiseCatError/meowdisplay/commit/50a19e74e507ce0ed10d26f88f36a2390ba5641d))
* **remote-access:** hide network details until asked ([f0adc93](https://github.com/raiseCatError/meowdisplay/commit/f0adc9350171839f1f63a3a6974398cc0cbb5945))
* **remote:** connect through authenticated paired-node reports ([0777254](https://github.com/raiseCatError/meowdisplay/commit/07772545c258fc5ac28710a9ba86a3275b5bb828))
* **remote:** find a paired Mac's built-in node without a first session ([70d7cea](https://github.com/raiseCatError/meowdisplay/commit/70d7cead174ad9709a15b9d65338d211b5730dee))
* **remote:** find a paired Mac's node by its key tag, and say why it isn't ready ([38e6a58](https://github.com/raiseCatError/meowdisplay/commit/38e6a58ddd8a1d4c34ffa37ce6ede04eab2baddf))
* **remote:** resolve paired built-in nodes for Connect and recovery ([5e6fa80](https://github.com/raiseCatError/meowdisplay/commit/5e6fa800fd0fd3d8118b3e9b03d6bba7d1dd90e9))
* **tailnet:** libtailscale adapter and a local interop check ([b159b54](https://github.com/raiseCatError/meowdisplay/commit/b159b54066289070556d04cd283fb06658b0f28a))
* **tailnet:** load MeowTailnet lazily and add the integrated Tailscale controller ([fc7fd06](https://github.com/raiseCatError/meowdisplay/commit/fc7fd06fa2746dd21c1c10ec7115c2a0c8f0928b))
* **tailnet:** route MeowDisplay's own connections through the integrated node ([533db12](https://github.com/raiseCatError/meowdisplay/commit/533db129770ccb677badf4a3011c2e2c476e8b65))
* **tailnet:** the TailnetNode boundary and the loopback bridge for an embedded node ([2c21b45](https://github.com/raiseCatError/meowdisplay/commit/2c21b4560707823f2a3cf150bd0b1a86c70280bb))
* **tailscale:** optional built-in Tailscale node, off by default ([ecb2ce6](https://github.com/raiseCatError/meowdisplay/commit/ecb2ce677e19a320e370e89e2c7f028115b65efb))
* **tailscale:** show the signed-in account, masked ([b5ed6f9](https://github.com/raiseCatError/meowdisplay/commit/b5ed6f9e0ba2f9ba3435e9aee95c689630fc3067))
* **tailscale:** show the signed-in account, masked, and say what sign-out leaves alone ([1661266](https://github.com/raiseCatError/meowdisplay/commit/166126651e5754e2c26c07ee778cd0816dff4053))


### Bug Fixes

* **ci:** retain the producer attempt for reused simulator builds ([1dc89d8](https://github.com/raiseCatError/meowdisplay/commit/1dc89d8a7fa8ac94e8bf83c71c0d1ef3022931fe))
* **ci:** retain the upload attempt when GitHub reuses a build ([de2d3c8](https://github.com/raiseCatError/meowdisplay/commit/de2d3c8eda06e419a854bbf06f2d4e8621f7599a))
* **ci:** verify Duo shards against the executed upload ([78b4502](https://github.com/raiseCatError/meowdisplay/commit/78b45022a3fea93ea1694f77520ba342d3317790))
* **cursor:** invalidate sprite geometry and reject outdated encodes across resets ([45740f2](https://github.com/raiseCatError/meowdisplay/commit/45740f29737bf8262940cf26447e963ed611b38d))
* **debug:** refuse inbound QUIC on a route the test policy excludes, before adoption ([c7cbdbb](https://github.com/raiseCatError/meowdisplay/commit/c7cbdbb0d2b668a6cc0e54de336125f5870215aa))
* **ios:** Backspace reaches the Mac when the local keyboard text is empty ([29387d4](https://github.com/raiseCatError/meowdisplay/commit/29387d416c251df85b1c5051b668287dfdac5f5b))
* **ios:** Backspace reaches the Mac when the local keyboard text is empty ([#345](https://github.com/raiseCatError/meowdisplay/issues/345)) ([7b3cda1](https://github.com/raiseCatError/meowdisplay/commit/7b3cda187b913fa2c046807493cf0ce1fe69b6a0))
* **ios:** Home's Connect asks the Mac its row names ([798635f](https://github.com/raiseCatError/meowdisplay/commit/798635f3191ee0ee366475c02956ce100508e415))
* **ios:** keep control and window-card glyphs above Liquid Glass ([e4796e7](https://github.com/raiseCatError/meowdisplay/commit/e4796e7086bd9a2b41242adf3d84b08b110e0508))
* **ios:** recognize verified built-in routes in remote setup ([3446215](https://github.com/raiseCatError/meowdisplay/commit/3446215144ca6492148d4650b1b820aae1627920))
* **mac:** keep remote connections ready for the whole still spell ([05b39a9](https://github.com/raiseCatError/meowdisplay/commit/05b39a915a9a1340bc196d51dfc327d1fa5da9ee))
* **mac:** keep remote connections ready while the connection lasts ([2eab664](https://github.com/raiseCatError/meowdisplay/commit/2eab66411732fc6a32427db821256a2a5e1e3d6b))
* **mac:** keep still-screen refinement out of paused capture and late delivery ([b59a8cb](https://github.com/raiseCatError/meowdisplay/commit/b59a8cb046f5c881fd15bbfe9215df29ccfa40ba))
* **mac:** read the closed-lid setting without running the main run loop ([2ce176c](https://github.com/raiseCatError/meowdisplay/commit/2ce176c1136d29e259e7f4849a39b3674b5eff55)), closes [#370](https://github.com/raiseCatError/meowdisplay/issues/370)
* **mac:** read the closed-lid setting without running the main run loop ([#370](https://github.com/raiseCatError/meowdisplay/issues/370)) ([295adb9](https://github.com/raiseCatError/meowdisplay/commit/295adb9a3a8146a5f6752faa0e7726e5eb544517))
* **mac:** refine still screens after 600 ms, at 8 Mbit/s or more ([7c64e6a](https://github.com/raiseCatError/meowdisplay/commit/7c64e6a36010b2b67183a4e256a7d4d1dd5cdffa))
* **mac:** say Keep Remote Connections Ready uses extra data while connected ([50de20d](https://github.com/raiseCatError/meowdisplay/commit/50de20d0c9afd7550f10f764b5369d1332a994a5))
* **mac:** say where Extend display resolution is set in Settings ([0483545](https://github.com/raiseCatError/meowdisplay/commit/04835458c0dee9cda0acf060123686a298b3e8e7))
* **mac:** say where Extend display resolution is set in Settings ([89adec8](https://github.com/raiseCatError/meowdisplay/commit/89adec89f8e9e12b774b91c183673c0c315a61c0))
* **mac:** start keep-warm when a receipt first shows a slow path ([d22d9cf](https://github.com/raiseCatError/meowdisplay/commit/d22d9cf695dbce1c659b3a55f2e32485936640cb))
* **mac:** time keep-warm from the last write, not the receipt ([a2ddfef](https://github.com/raiseCatError/meowdisplay/commit/a2ddfefb4197dc5c57d93bc65025f72297e569c5))
* **net-lab:** compile against tailnet refs that include [#399](https://github.com/raiseCatError/meowdisplay/issues/399) ([3f0899c](https://github.com/raiseCatError/meowdisplay/commit/3f0899c9b0deca3e269bea1f418d136b23e0ac53))
* **net-lab:** run on stock macOS and fail when nothing was measured ([1318742](https://github.com/raiseCatError/meowdisplay/commit/13187425f99978a9f271c1c649b3dfdaacc11ee6))
* **receiver:** free the video decoder and presenter with their owner ([f6dbb1d](https://github.com/raiseCatError/meowdisplay/commit/f6dbb1d871c31df4aad6b53ce32ed69cd73dc9b4))
* **release:** accept a team-signed framework's __LINKEDIT reservation, and nothing else ([70d0184](https://github.com/raiseCatError/meowdisplay/commit/70d018489f67caadb4cdbc0a1643e941baed6c75))
* **release:** accept a team-signed framework's __LINKEDIT reservation, and nothing else ([edf56c4](https://github.com/raiseCatError/meowdisplay/commit/edf56c43b63c4c5e17040426c6ca28c85b9f81ed))
* **release:** bind publication and the IPA upload to the bytes their checks verified ([bfcebe0](https://github.com/raiseCatError/meowdisplay/commit/bfcebe0e776e92c40b736253023c8cb235d89312))
* **release:** bind Tailscale packaging checks to the bytes that ship ([42c56b9](https://github.com/raiseCatError/meowdisplay/commit/42c56b9b854caa447a3b9c12c581e73b38e385e3))
* **release:** don't report a partly hand-released version as ready to publish ([83d3b46](https://github.com/raiseCatError/meowdisplay/commit/83d3b46792583179a667431130cfc5a8b78c3326))
* **release:** don't report a partly hand-released version as ready to publish ([21d0cb1](https://github.com/raiseCatError/meowdisplay/commit/21d0cb1d27692ca65fcd54dd1380c71a7d25edf1))
* **release:** keep the upload key out of the iOS build and read what is recorded from the IPA ([02ddd99](https://github.com/raiseCatError/meowdisplay/commit/02ddd99db22d36df915a1856f22b0012d0586b4c))
* **release:** report truncated Mach-O data instead of a traceback ([a4501d0](https://github.com/raiseCatError/meowdisplay/commit/a4501d06f6abd8483f0837fb2ed16305984b96c0))
* **remote:** end extended recovery on opt-out and expire dormant network monitors ([f7157da](https://github.com/raiseCatError/meowdisplay/commit/f7157da1caf468a3ae9514fd662d19f6de297cc3))
* **remote:** list every address a Mac shares, and resend it when it changes ([5696cca](https://github.com/raiseCatError/meowdisplay/commit/5696cca29f0cdacb8a1feb7cc22f560fbf55eaa7))
* **remote:** list every address a Mac shares, and resend it when it changes ([82194a9](https://github.com/raiseCatError/meowdisplay/commit/82194a95947cbe2556605384dd7c68f011fc698c))
* **remote:** rediscover recreated nodes and refresh availability after pairing ([a0e6dd0](https://github.com/raiseCatError/meowdisplay/commit/a0e6dd0ab3a5e204d097bedacaab45771ca0de9b))
* **remote:** Remote Access setup names Built-In Tailscale where the app has it ([a7fa95d](https://github.com/raiseCatError/meowdisplay/commit/a7fa95d55215009905c6dcc4b2075430ed32f1bd))
* **remote:** serialize endpoint updates and reject late reports after opt-out or Forget ([08465de](https://github.com/raiseCatError/meowdisplay/commit/08465deb8cd3483b8bd741fefcf545e6ebaeeaa4))
* **streaming:** account for send-gate loss and thermal limits on reconnect ([1be984d](https://github.com/raiseCatError/meowdisplay/commit/1be984d4dfca910d62d9b4e5f8a8e0ae56c489b0))
* **streaming:** after idle, budget from the newest receipt, not zero ([b3ac615](https://github.com/raiseCatError/meowdisplay/commit/b3ac615711acacfd6f30ea2291764b84ba66a640))
* **streaming:** bound remote video delay with receiver receipts ([f9227bf](https://github.com/raiseCatError/meowdisplay/commit/f9227bfa2187b3b7c0958080c964c929d6ec9746))
* **streaming:** bound remote video delay with receiver receipts ([5d8df71](https://github.com/raiseCatError/meowdisplay/commit/5d8df71e8d3c0ee556fa06c2660e74e99dc344b1))
* **streaming:** distinguish send-gate loss and refresh limits on reconnect ([aefe711](https://github.com/raiseCatError/meowdisplay/commit/aefe711610c74f58551de7a4134d54f5739cbda7))
* **streaming:** expire idle receipt samples before admitting captures ([1d83a0f](https://github.com/raiseCatError/meowdisplay/commit/1d83a0f36fc7ef1252d3a9d72bb168acb263db02))
* **streaming:** expire idle receipt samples before admitting captures ([49d6f12](https://github.com/raiseCatError/meowdisplay/commit/49d6f129a382f4540d37d04a717299a15cf4a57f))
* **streaming:** harden video receipts after review ([0e58a82](https://github.com/raiseCatError/meowdisplay/commit/0e58a8247cf76a8c6fef15da1f738171d8ba1eda))
* **streaming:** keep the delivery window in charge through receipt silence ([74fa72b](https://github.com/raiseCatError/meowdisplay/commit/74fa72b121bd63cbbf88713bd6919d3dbafab9bc))
* **streaming:** keep the delivery window in charge through receipt silence once receipts flowed ([b932022](https://github.com/raiseCatError/meowdisplay/commit/b9320220c7ad0a31713c8fca041d61cd15d3ecca))
* **streaming:** Latency priority's delivery-window slack from 40 to 80 ms ([e964786](https://github.com/raiseCatError/meowdisplay/commit/e96478651ccf447484412e51759ef379b032ca76))
* **streaming:** Latency priority's delivery-window slack from 40 to 80 ms ([4428a09](https://github.com/raiseCatError/meowdisplay/commit/4428a09ee6af04a3f0dbd7e4e30f53e54ac3e1dc))
* **streaming:** receivers advertise video receipts in the hello, so the window holds from the first frame ([1bea78d](https://github.com/raiseCatError/meowdisplay/commit/1bea78dd05a99e00dcd38ebc21376f830dddab91))
* **streaming:** receivers advertise video receipts in the hello, so the window holds from the first frame ([9a30ac3](https://github.com/raiseCatError/meowdisplay/commit/9a30ac32bd665094bbcb79d9c97195ae29af4d11))
* **tailnet:** descriptor, lifecycle and peer-record fixes from review R-007 ([a30417a](https://github.com/raiseCatError/meowdisplay/commit/a30417aff7334c5f3308c8645c309555ad9b31d7))
* **tailnet:** drop a relay's peer record before either side sees the end ([283608c](https://github.com/raiseCatError/meowdisplay/commit/283608c8b029b27d125b0b262339ec83cf40228a))
* **tailscale:** address review R-008 of the app integration ([2f05ab3](https://github.com/raiseCatError/meowdisplay/commit/2f05ab38fe7b7e09ef3647ff230d10f38a601568))
* **tailscale:** address the packaging and release review ([6119fc5](https://github.com/raiseCatError/meowdisplay/commit/6119fc52228de22488a36d9bbade7daa01286fd1))
* **tailscale:** bound a built-in dial at 10 s ([b870d2e](https://github.com/raiseCatError/meowdisplay/commit/b870d2e6200e28d73da0f9ab3820f2a85446771e))
* **tailscale:** close a server whose start is under way; guard its error state ([bf2e216](https://github.com/raiseCatError/meowdisplay/commit/bf2e216ec04341fc0e2cea33414f580cbc823b8d))
* **tailscale:** close listeners and relays when reauthorization is required ([8f9990c](https://github.com/raiseCatError/meowdisplay/commit/8f9990c1270fc4a70190e25c5e9513712f6a7519))
* **tailscale:** compare the framework's notices with the license texts it links ([af2cd11](https://github.com/raiseCatError/meowdisplay/commit/af2cd11871f387d78b0a91ccbf327e83fa75b89a))
* **tailscale:** drop a late listener of a failed open attempt ([928a136](https://github.com/raiseCatError/meowdisplay/commit/928a136108a373e8dc1fa3bd366c3ecc4a5c64e9))
* **tailscale:** fail the build when a libtailscale patch does not apply ([bece10d](https://github.com/raiseCatError/meowdisplay/commit/bece10d610335a00309f5459e7c6fd33c4988042))
* **tailscale:** find the notices' license files without a fork per directory ([9fc28b9](https://github.com/raiseCatError/meowdisplay/commit/9fc28b90fc2dfe92a46a4ee44c6c050f49c41a3f))
* **tailscale:** give each Mac app its own built-in node state ([785ab22](https://github.com/raiseCatError/meowdisplay/commit/785ab22d58397b7b1c5c58efcdbe5fa0cb2580d7))
* **tailscale:** include the endpoint filter when compiling the interop check ([2e30f30](https://github.com/raiseCatError/meowdisplay/commit/2e30f30588fa0c67d619506cdb985515c6d21388))
* **tailscale:** keep each accepted connection's descriptor until C has it (R-009) ([d0bf172](https://github.com/raiseCatError/meowdisplay/commit/d0bf1728c494b024d99297fc6c2e0898618f058d))
* **tailscale:** let the node's sockets follow the system's routes ([6350eed](https://github.com/raiseCatError/meowdisplay/commit/6350eed8c498d855b1af8cefac437edfdfd70719))
* **tailscale:** one start gate for every call that can start the server ([66d3f46](https://github.com/raiseCatError/meowdisplay/commit/66d3f468e0c73ec83af4aeb027a5021e12ef78d7))
* **tailscale:** open a service again when its accept loop ends ([a373b37](https://github.com/raiseCatError/meowdisplay/commit/a373b37362fbeec574bb797b0fb0ba81277d5980))
* **tailscale:** read the Mac's node tag only when the built-in node is offered ([46b2720](https://github.com/raiseCatError/meowdisplay/commit/46b272039a7627d4f9dbbbd043c60147d5a55419))
* **tailscale:** read the TestGetRemoteAddr failure reason from the whole log ([e7323b5](https://github.com/raiseCatError/meowdisplay/commit/e7323b5c7a39dd37d6283c671838c936caf96ad6))
* **tailscale:** restore standalone interop compilation ([df32f9d](https://github.com/raiseCatError/meowdisplay/commit/df32f9ddf6e106b4536ca97206a49882d4dedd4f))
* **tailscale:** rework patch 0003 after review ([5212d20](https://github.com/raiseCatError/meowdisplay/commit/5212d203d199a8cad27a3dc81e8d839776947b49))
* **tailscale:** serialize accept reads and close listeners with their server ([8c8cc43](https://github.com/raiseCatError/meowdisplay/commit/8c8cc43ca569453833a193bb79a6e9a95d54ecf0))
* **workspace:** keep a pane's menu bar in its tab row ([2bfe506](https://github.com/raiseCatError/meowdisplay/commit/2bfe5065abc2ccabadaf4fb57e9847d6cb44dd92))
* **workspace:** keep a pane's menu bar in its tab row ([311476f](https://github.com/raiseCatError/meowdisplay/commit/311476ffa0c689bd490fe91baab9e433f94c5133))


### Performance Improvements

* **calculator:** index defined names so long sheets cost linear time ([fe2afb5](https://github.com/raiseCatError/meowdisplay/commit/fe2afb561fe9b511ad531945d077b183524a2f8f))
* faster Annex-B handling on the receiver and the sender ([e00c3cf](https://github.com/raiseCatError/meowdisplay/commit/e00c3cf640c97c70fc08101127d07127e4836d7a))
* **ios:** reuse trackpad trail expiry work and drop expired presses ([6b324b4](https://github.com/raiseCatError/meowdisplay/commit/6b324b4518fbedb13ae15270a82f58b5b9500ec9))
* **receiver:** release a delivered QUIC frame's buffer while the next one waits ([039ece8](https://github.com/raiseCatError/meowdisplay/commit/039ece896cb1669ccee87b4528b6011237672e66))
* **receiver:** release a delivered QUIC frame's buffer while the next one waits ([d2102a1](https://github.com/raiseCatError/meowdisplay/commit/d2102a140a0f278940269dc71a9fec4cd5d170e2))
* **receiver:** split Annex-B frames by jumping between zero bytes ([39eb325](https://github.com/raiseCatError/meowdisplay/commit/39eb325fb267b8855ac2442df930c763b1230afa))
* **receiver:** stop copying a QUIC media frame's buffer on every chunk ([da4d4c4](https://github.com/raiseCatError/meowdisplay/commit/da4d4c4381536c49d7d66d57ac7217ea323dd9cc))
* **remote:** decode stored endpoints once per paired discovery pass ([124b36b](https://github.com/raiseCatError/meowdisplay/commit/124b36b4ce3ea4b8035da98ac83e68c29d2367f7))
* **sender:** bring an armed retry forward for a late frame ([f39dc52](https://github.com/raiseCatError/meowdisplay/commit/f39dc522d1b7cb6290045a0064fd11657124f078))
* **sender:** hold display frames that waited behind a busy encoder ([16e7b2e](https://github.com/raiseCatError/meowdisplay/commit/16e7b2e1a7e86fb9854290cda5fc6836c77dcb92))
* **sender:** leave late holds out of the encoder-busy share ([0bbfb60](https://github.com/raiseCatError/meowdisplay/commit/0bbfb6002f6a0e9e7985b70de2a44f826cf463e1))
* **sender:** package each encoded frame with one copy ([2c2df38](https://github.com/raiseCatError/meowdisplay/commit/2c2df386950771da8c854b473cb18b012ad21004))
* **sender:** retry a late frame at the rate limit's deadline ([ac1711c](https://github.com/raiseCatError/meowdisplay/commit/ac1711c87b82fba1ac8de5af8b673c99bb01dfda))

## [2.2.0](https://github.com/raiseCatError/meowdisplay/compare/v2.1.0...v2.2.0) (2026-11-29)

**MeowDisplay 2.2** for Mac, iPhone and iPad.

- **Auto-Pan** (iPhone and iPad): when you're zoomed in, the view follows the pointer to the edge,
  with touch, Trackpad mode, a mouse or a trackpad.
- **Display Overview (Beta)** and **Arrange Displays (Beta)**: see every Mac display in one view,
  and move displays from your iPhone or iPad. The Mac asks first unless it always allows that device.
- **Display Scaling** (Mac): larger text and controls for a device you use as an extended display.
- **Stay Awake with Lid Closed** (Mac, optional): keep a MacBook available with its lid closed.
- **Active Connection**: Settings shows how each device is connected.
- **Rearrange Controls**, a floating calculator, Find the Pointer, Use Less Data, and a Mac Asleep
  screen with Wake Mac.

Downloads: `MeowDisplay.dmg` (macOS 14 or later) and `MeowDisplayReceiver.dmg` (macOS 12 or later).
iPhone and iPad: update from the App Store. MeowDisplay 2.0 for Android works with Mac 2.2 and
doesn't get these features; the Android entries below are in the source and ship with a later
Android release.


### Features

* **arrange:** edit the Mac display arrangement with confirmation and revert ([6dad6b5](https://github.com/raiseCatError/meowdisplay/commit/6dad6b569d82567620af8e276f2fa45a3df8f296))
* Auto-Pan everywhere, with On/Off/Custom, and What's New after updating ([96e86ce](https://github.com/raiseCatError/meowdisplay/commit/96e86ced7907bd0145cd6b9e422f43cb457fdeac))
* **auto-pan:** every pointer input follows or edge-scrolls; Active Connection status ([6b0ee8e](https://github.com/raiseCatError/meowdisplay/commit/6b0ee8e2130f1745f8c46b091336152a7e20fdd7))
* **calculator:** floating, resizable calculator with history, scientific keys and notes ([1879872](https://github.com/raiseCatError/meowdisplay/commit/187987205d87839e5283607d5466b510eb261b4f))
* **calculator:** natural-language notes with everyday answers, round keys ([ea62cd6](https://github.com/raiseCatError/meowdisplay/commit/ea62cd690323eee2f3e1615bbdf5e957306d1c03))
* **controls:** add Command-Q with conservative palette migration ([09b0dbe](https://github.com/raiseCatError/meowdisplay/commit/09b0dbeea4ad138227b01e859054bdd1d85d4e51))
* **controls:** add Command-T New Tab to the default Command palette ([0a679ef](https://github.com/raiseCatError/meowdisplay/commit/0a679ef0dbbc194fa28f0dc1bfb875ae4cb89697))
* **controls:** arrow keypad modifiers toggle on touch, full-size keys, key preview ([1daec89](https://github.com/raiseCatError/meowdisplay/commit/1daec89b986a8177f036ede09f0cae87f4874944))
* **controls:** Rearrange Controls with Home Screen style wiggle ([7746d8b](https://github.com/raiseCatError/meowdisplay/commit/7746d8b846383cfb6dee9c6d058ce0d3528448ad))
* **controls:** stage command tray, input cleanup and Command-Q for 2.2 ([2abe2e8](https://github.com/raiseCatError/meowdisplay/commit/2abe2e85772ed91541a29b247c0c949a81d51fba))
* **controls:** the keypad's modifier row is one segmented capsule ([8be3cff](https://github.com/raiseCatError/meowdisplay/commit/8be3cff3b87e1d0ed7db59811662b26c665341e7))
* **cursor:** geometry for an off-screen cursor locator ([73efe69](https://github.com/raiseCatError/meowdisplay/commit/73efe6936f5197843b7313829606c2c2f67b9d8e))
* **cursor:** off-screen locator for a Mac cursor on another display ([744da37](https://github.com/raiseCatError/meowdisplay/commit/744da377c84273c9bb1a3634f9d3b4c93d5d7a6e))
* **cursor:** re-entry marker and Mac receiver locator ([e92ca96](https://github.com/raiseCatError/meowdisplay/commit/e92ca961b3ae051d83489c43a37de118d07f7202))
* **cursor:** stage display targeting and off-screen locator for 2.2 ([9526aaa](https://github.com/raiseCatError/meowdisplay/commit/9526aaa0cd0fd710d66a242dbb68ab96b13abf9b))
* **cursor:** Window mode locator when the Mac cursor is over no pane ([a024d00](https://github.com/raiseCatError/meowdisplay/commit/a024d00965f35064a8fd806667cb41ec4f6e178c))
* **diagnostics:** colour metadata extraction, SPS VUI parser and consistency summary ([#241](https://github.com/raiseCatError/meowdisplay/issues/241)) ([bbc043c](https://github.com/raiseCatError/meowdisplay/commit/bbc043c1719b1addc64cc206081f3f902739e9ab))
* **diagnostics:** developer view with stage table, verdict and export ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([132aac9](https://github.com/raiseCatError/meowdisplay/commit/132aac9ecb9a53ee9fb5785d99938a8d802eaa4b))
* **diagnostics:** opt-in streaming diagnostics core, classifier and redacted export ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([d093643](https://github.com/raiseCatError/meowdisplay/commit/d0936434c984c404aa82dc2ecc1e6e157010343b))
* **diagnostics:** record pipeline stages on the Mac sender and receivers ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([b907a05](https://github.com/raiseCatError/meowdisplay/commit/b907a05fe9e54f489a0a1f0aa0050df3f1e987d8))
* **diagnostics:** sample colour metadata at the encoder and receiver format hooks, show it in the developer view ([#241](https://github.com/raiseCatError/meowdisplay/issues/241)) ([b8e78e3](https://github.com/raiseCatError/meowdisplay/commit/b8e78e3fe16b478b0fe93af1b6eb75a0792b5605))
* **duo:** stage adaptive iPhone layouts after Extend sizing ([90d6e9e](https://github.com/raiseCatError/meowdisplay/commit/90d6e9e6130aed16ef9ef78379e2587826c87810))
* **extend:** combine physical sizing and Desktop Size for 2.2 ([35f1482](https://github.com/raiseCatError/meowdisplay/commit/35f148262244e5a074e1c3cce851f8bbc27e7e37))
* **extend:** Desktop Size for larger text on the extended desktop ([31b451b](https://github.com/raiseCatError/meowdisplay/commit/31b451ba2495d48ac7ac7fcdd6f3faac0bc72ea4))
* **extend:** Desktop Size picker in the Mac Receiver ([dc8c91a](https://github.com/raiseCatError/meowdisplay/commit/dc8c91a1a5bcf1d63cb25bc369a07c1305692736))
* **home:** say on the kept-session card when clipboard sharing is still on ([5155c12](https://github.com/raiseCatError/meowdisplay/commit/5155c12ed423e50d0d1c344edfd68240a28f1bfc))
* integrate adaptive Automatic Beta and Performance Lab ([84a7810](https://github.com/raiseCatError/meowdisplay/commit/84a7810a9f7a9b76e546c7a22b9f29895ee66c21))
* integrate app-first fullscreen and exit recovery ([18c6bfd](https://github.com/raiseCatError/meowdisplay/commit/18c6bfd2496114f0b6d6aa19deb2859122c026e7))
* integrate MeowDisplay 2.2 for QA ([dcc9a94](https://github.com/raiseCatError/meowdisplay/commit/dcc9a94741ef08020f81a49b252edfb1a7597223))
* integrate opt-in streaming diagnostics ([9870b57](https://github.com/raiseCatError/meowdisplay/commit/9870b57b3f2d2f58e5c6a394c7e9b7f2bc55b93d))
* integrate the existing Overview pane source ([448d47b](https://github.com/raiseCatError/meowdisplay/commit/448d47b1bf4c4dd4026ac4ed42e618c8c286fc71))
* **mac-receiver:** Use Less Data setting (Automatic/On/Off) for parity with iOS ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([03db621](https://github.com/raiseCatError/meowdisplay/commit/03db6217f23ec1587decd947deea61b1a2a3de4b))
* **mac:** optional Stay Awake with Lid Closed, with conservative SleepDisabled ownership ([867bccf](https://github.com/raiseCatError/meowdisplay/commit/867bccfb649770888a5781245fe60d5a7447f75e))
* **mac:** scope display arrangement approval to a paired device ([96f50ce](https://github.com/raiseCatError/meowdisplay/commit/96f50ce5a5387bc3a760781453cd4826571dbf88))
* **overview-pane:** iPad side of the Overview pane ([076b4a5](https://github.com/raiseCatError/meowdisplay/commit/076b4a5fa70c11c3302944b32e70d9ab2b3d5658))
* **overview-pane:** Mac side and shared model for an Overview pane source ([5b1bc0d](https://github.com/raiseCatError/meowdisplay/commit/5b1bc0dfd59ea1ad14819cc8393bbfdd3f5b9251))
* **overview:** display arrangement map in the gallery ([1fce280](https://github.com/raiseCatError/meowdisplay/commit/1fce280e759e258f804d87b2d230de9d8c34ff1d))
* **overview:** display arrangement model and camera ([ca01bd3](https://github.com/raiseCatError/meowdisplay/commit/ca01bd35d3faab0d993dd9160f16b568caa2060b))
* **overview:** full-screen interactive display overview ([583303e](https://github.com/raiseCatError/meowdisplay/commit/583303e6286f432607f48fe107a75509fef995cc))
* **overview:** Identify Displays and Move Cursor Here in the overview; one feature entry for display actions ([1b93c9f](https://github.com/raiseCatError/meowdisplay/commit/1b93c9f5485c8a7d5d85f3bccce7e922d839a42f))
* **overview:** identify displays, move cursor to a display, fresh arrangement on display changes ([2b80a90](https://github.com/raiseCatError/meowdisplay/commit/2b80a901e61775075baafb4c6a9b2d7b9df0a698))
* **overview:** show the Mac cursor in the overview ([76307eb](https://github.com/raiseCatError/meowdisplay/commit/76307ebffd4d7768aec1b2f1b425706cd9d3b4e0))
* **overview:** stage Beta arrangement editing with Duo and cursor support ([ad36f35](https://github.com/raiseCatError/meowdisplay/commit/ad36f35bf04d445dc5791c4d898117128111e46d))
* **perf-lab:** analysis tool, report template, compare mode and docs ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([2a05e36](https://github.com/raiseCatError/meowdisplay/commit/2a05e3622967a6a672331d66a8afc0d3e8b51b62))
* **perf-lab:** frame-ID strip, receiver frame-ID reader and lab window accessor ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([c2fd22c](https://github.com/raiseCatError/meowdisplay/commit/c2fd22c640a7192ed9f62d06f892d107b2362922))
* **perf-lab:** scenarios, run controller, fixture window, panel and synthetic self-test ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([f60909a](https://github.com/raiseCatError/meowdisplay/commit/f60909a1c0d79cdf6c33c16b8b6b93522cf589c7))
* **receiver:** Use Less Data setting, one-time suggestion and effective refresh ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([8957367](https://github.com/raiseCatError/meowdisplay/commit/895736775bcec2a937e512fc7f7ad8daacea79f1))
* **shared:** describe verified Mac-to-Mac Thunderbolt paths ([#291](https://github.com/raiseCatError/meowdisplay/issues/291)) ([ca93133](https://github.com/raiseCatError/meowdisplay/commit/ca931336d0b962daccd9d36dc1c3a2f95b392be9))
* **sleep:** say when the Mac is asleep and offer Wake Mac on a live session ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([b730919](https://github.com/raiseCatError/meowdisplay/commit/b7309198fa2a08c54c3ae8952736478213a1e82a))
* **sleep:** Settings and Back to Home on the asleep cover ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([61bb963](https://github.com/raiseCatError/meowdisplay/commit/61bb9638b736c502e4c6b13c4250f9fd456fb91d))
* **streaming:** adaptive wire keys, receiver telemetry and data-saving policy ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([8a28352](https://github.com/raiseCatError/meowdisplay/commit/8a283526792e375763855f572057861441f7909d))
* **streaming:** network cost model and once-only metered suggestion ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([c850482](https://github.com/raiseCatError/meowdisplay/commit/c8504826f5b15d80f48959fb3446aa11466bf878))
* **streaming:** per-receiver adaptive Automatic controller ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([24ced0a](https://github.com/raiseCatError/meowdisplay/commit/24ced0a21f44939006f2b3513d4744286e6f6707))
* **streaming:** refresh/FPS negotiation model for adaptive Automatic ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([a385d8f](https://github.com/raiseCatError/meowdisplay/commit/a385d8f2af62f940324783e3d219aa571d452233))
* **streaming:** wire adaptive Automatic into the Mac sender behind a Beta switch ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([d0f0668](https://github.com/raiseCatError/meowdisplay/commit/d0f066852104c40b0d3b079004f2ce8a769fd9d3))
* **trackpad:** border on the display's rounded edges, dots inside it, quiet touch trail ([44d3f1a](https://github.com/raiseCatError/meowdisplay/commit/44d3f1a8f458edf14c56a9c373a64fd1bb987847))
* **window-mode:** display arrangement geometry in the window catalog ([a278209](https://github.com/raiseCatError/meowdisplay/commit/a278209dcf8d6c58e34944500728c04d1bff9a31))
* **window-mode:** mark the real Mac pointer in Full Desktop panes; pointer rests with the tray ([29ed1b4](https://github.com/raiseCatError/meowdisplay/commit/29ed1b4fc6f403109106b2af9297e6ad71ff4206))
* **workspace:** add a session-owned extended display tab ([461d9a8](https://github.com/raiseCatError/meowdisplay/commit/461d9a82a6c1c2b4623f603d6cd05a4e687303d3))


### Bug Fixes

* 2.2 QA round 2 (calculator, local route, window mode, rearrange controls) ([a7c01a2](https://github.com/raiseCatError/meowdisplay/commit/a7c01a2cc7e69c3656d85755d50bbdaeb7e078ba))
* **adaptive:** a raster re-check that never matches stops after two retries ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([1586858](https://github.com/raiseCatError/meowdisplay/commit/158685867e2ef850d273fbcc7c804a4e64d6c122))
* **adaptive:** a return from data saving waits for a dwell and lands whole ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([d71c345](https://github.com/raiseCatError/meowdisplay/commit/d71c34514b27257f213a6601cc0c7973684f08a1))
* **adaptive:** a still screen is not lost receiver telemetry ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([5ca7eb8](https://github.com/raiseCatError/meowdisplay/commit/5ca7eb8b5c5f883ba5d0bb12ae96fbc70704f6d6))
* **adaptive:** bound the stored Use less data dismissal count ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([601ba8e](https://github.com/raiseCatError/meowdisplay/commit/601ba8ea70a9b8f02feffea11be193a685eb5579))
* **adaptive:** no raster restart with the switch off; limiter, telemetry loss and lock-screen gaps ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([8a77fd6](https://github.com/raiseCatError/meowdisplay/commit/8a77fd670eaeab5f6434f33d9abceba6613fe1fb))
* **adaptive:** recover on real evidence, one restart limiter per receiver, pre-ceiling raster ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([e83ee16](https://github.com/raiseCatError/meowdisplay/commit/e83ee16b09207ca4e2f9ee4626a403e7ea37f231))
* **adaptive:** switch-off state returns after a data-saving episode; call-site tests ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([f8ab520](https://github.com/raiseCatError/meowdisplay/commit/f8ab5206f6347ee771ea5e6f244f34148d78ec2a))
* address review of the 2.2 QA round 2 changes ([49b3016](https://github.com/raiseCatError/meowdisplay/commit/49b3016e5b6eacc548ab69ba0499036f39fc2676))
* **android:** keep Window view chrome on the picture while it eases ([d37722c](https://github.com/raiseCatError/meowdisplay/commit/d37722c81c0a3e4c296f4cbaafd826e0b1d585e6))
* **android:** keep Window view chrome on the picture while it eases ([#92](https://github.com/raiseCatError/meowdisplay/issues/92)) ([e520e65](https://github.com/raiseCatError/meowdisplay/commit/e520e65b5ea0685dd83445c929a3459becbdd7cf))
* **android:** show the Mac's Streaming Mode and Custom frame rate ([9ac96a2](https://github.com/raiseCatError/meowdisplay/commit/9ac96a24cbb7a121e03603bd8271a842daac754d))
* **android:** show the Mac's Streaming Mode and Custom frame rate ([#142](https://github.com/raiseCatError/meowdisplay/issues/142)) ([b0317c5](https://github.com/raiseCatError/meowdisplay/commit/b0317c54b6a19563d82ef86a00d76c4ee322aa55))
* **app-list:** find apps on external drives and behind links ([cd0700b](https://github.com/raiseCatError/meowdisplay/commit/cd0700bdd7d766a7135f20e9e5c1254d2af9618e))
* **arrange:** bind approval and rollback to the reviewed layout ([d7269a2](https://github.com/raiseCatError/meowdisplay/commit/d7269a22cd9e9f3591f6b77a23a5d8333d5409f8))
* **arrange:** record the own display's restored spot when an edit is put back ([5c99866](https://github.com/raiseCatError/meowdisplay/commit/5c998668f8c9be0c3446dafc141f30f6fbd2e68b))
* **arrange:** restore valid preview origins after in-place resizing ([3d6c4f3](https://github.com/raiseCatError/meowdisplay/commit/3d6c4f362c3979b6804ba858a9a03ccdbe0d3dc7))
* **audio:** recover an absent audio-only capture carrier ([5db77d9](https://github.com/raiseCatError/meowdisplay/commit/5db77d91150cb95a0a46be90efdb103b29ddfda6))
* **audio:** recover an absent audio-only capture carrier ([b8c3830](https://github.com/raiseCatError/meowdisplay/commit/b8c3830090db4c8a863fb1ccae2ccf3b9f120b94))
* **audio:** retry failed audio-only capture rounds ([f12cec0](https://github.com/raiseCatError/meowdisplay/commit/f12cec0974bf6cad73ecf08e2cb11d4ff67cbfd0))
* **auto-pan, whats-new:** Codex round 30 fixes ([0b8a119](https://github.com/raiseCatError/meowdisplay/commit/0b8a1191c136b79b5d8b712cbd96844ec64c5421))
* **auto-pan, whats-new:** Codex round 31 fixes ([ec8aebe](https://github.com/raiseCatError/meowdisplay/commit/ec8aebe923a495453497b4fc8433ec702cd5b32b))
* **auto-pan, whats-new:** Codex round 32 fixes ([21989c0](https://github.com/raiseCatError/meowdisplay/commit/21989c07f03e6d126d2a96a9f40241228eb41f59))
* **auto-pan:** Codex round 33 fixes ([83b2f4f](https://github.com/raiseCatError/meowdisplay/commit/83b2f4fae8f3b214001cbdf3429fabcf9393e2ba))
* **auto-pan:** Codex round 34 fixes ([54c34b8](https://github.com/raiseCatError/meowdisplay/commit/54c34b873e98546de3b2f6f16e8ca9e5086dba58))
* **auto-pan:** Codex round 35 fixes ([f5b3a05](https://github.com/raiseCatError/meowdisplay/commit/f5b3a05bbe54e61a7337cd81a976c0a5a3c1a29b))
* **auto-pan:** Window mode panes and floats follow Trackpad mode's pointer ([c3190c4](https://github.com/raiseCatError/meowdisplay/commit/c3190c463f68f3a099293973bf9bf50f9593a59d))
* **calculator, rearrange:** Codex r28 fixes ([6b7df97](https://github.com/raiseCatError/meowdisplay/commit/6b7df9762ba0f93645722fd5bc847127094c7226))
* **calculator:** cut a dragged window at the screen's edge as floats are ([6b58db7](https://github.com/raiseCatError/meowdisplay/commit/6b58db7723ecd501de91bdb9472f68c2f9312aeb))
* **calculator:** flat panel background instead of a gradient ([41bb51a](https://github.com/raiseCatError/meowdisplay/commit/41bb51a2bb3c59fb2ea29a1003504cbfc6b159a5))
* **calculator:** off by default; a saved choice always stands ([013300f](https://github.com/raiseCatError/meowdisplay/commit/013300fca0b533819ae3686bc417a3dfb757ecb5))
* **calculator:** recheck before a queued notes keyboard resign ([75a5c69](https://github.com/raiseCatError/meowdisplay/commit/75a5c696de2f0b613cd79ad6ab47ff3dbc84fef6))
* **calculator:** the button's accessibility element is made after it is placed ([7fcabea](https://github.com/raiseCatError/meowdisplay/commit/7fcabeab61b9b515473883084eaa69be8b057e21))
* **calculator:** the calculator button is a real Button that carries its own accessibility ([b22fa28](https://github.com/raiseCatError/meowdisplay/commit/b22fa28ea6d2a0af657b3f27536b7028ddd33f48))
* **calculator:** the launcher's frame is its own, so a tap on it opens the panel ([03fcb90](https://github.com/raiseCatError/meowdisplay/commit/03fcb90a6d3e6d500a2d5802de6f7c212ad9022f))
* **calculator:** the stash strip is a clean card that slides along its edge ([3d351d4](https://github.com/raiseCatError/meowdisplay/commit/3d351d472e5a0ee3afe2a00048db6a6aaf4d613c))
* **ci:** only a promotion run reports the promotion-gate check name ([82a816b](https://github.com/raiseCatError/meowdisplay/commit/82a816b1c69cb8eda5ccc920c4b02477a6d7027e))
* **ci:** only a promotion run reports the promotion-gate check name ([524ae0b](https://github.com/raiseCatError/meowdisplay/commit/524ae0b13ff50de78e2281a1bcf45121a61bb372))
* **ci:** verify the test-consumed diagnostics contract document ([374aff6](https://github.com/raiseCatError/meowdisplay/commit/374aff6e5fc4ad9aee5e1b630ee8ac96ae123713))
* Codex round 10 findings (one restore path, gesture cleanup, launcher beside gear, iPad obstacles, operator commas) ([0442251](https://github.com/raiseCatError/meowdisplay/commit/0442251f88a447a444070814ac5f40e2c3816005))
* Codex round 11 findings (iPad launcher with no Main rail, root and x/mod commas) ([3794103](https://github.com/raiseCatError/meowdisplay/commit/37941039e2524455dfc6adbcd6578535699f5d85))
* Codex round 12 findings (crowded iPad launcher, one clock per notes sheet, exact text reuse, operator commas) ([f9e5952](https://github.com/raiseCatError/meowdisplay/commit/f9e59526a6aa66ea8aadeffecd87d920ada9d07d))
* Codex round 13 findings (full-screen iPad fallback, operator words before a decimal comma) ([f1e7199](https://github.com/raiseCatError/meowdisplay/commit/f1e7199c5143083f9767a8e6a0881554c9f42d42))
* Codex round 14 findings (slide the crowded iPad launcher clear, combining marks in operator words) ([d5c22cc](https://github.com/raiseCatError/meowdisplay/commit/d5c22cc7887134bfeefc38b254b916bb0a14a217))
* Codex round 15 findings (no caption on the floating launcher, stash only where the strip can be tapped) ([702e9a1](https://github.com/raiseCatError/meowdisplay/commit/702e9a1d3aa92311482e7a77eb27b555e28047f0))
* Codex round 16 findings (time answers expire at a minute boundary, pane menu bar room, live drag frame, short stash bounds) ([14d5eac](https://github.com/raiseCatError/meowdisplay/commit/14d5eac4f5349374b9e79f8d495ebb5eafca6c62))
* Codex round 17 findings (pane menu bar row clear of controls, dragged calculator clipped to its bounds, stash keeps the chosen size) ([61fec65](https://github.com/raiseCatError/meowdisplay/commit/61fec651952a24c07400c4e1c8ee5d9f0372ad55))
* Codex round 18 findings (menu bar row fits the whole bar inside the pane, cut-off calculator takes no touches) ([8b53b6f](https://github.com/raiseCatError/meowdisplay/commit/8b53b6fd0c5d69f2339f632c91cc22ac005cf011))
* Codex round 19 findings (menu bar row fits exactly and never leaves its pane) ([de6f3a4](https://github.com/raiseCatError/meowdisplay/commit/de6f3a4cf97223ff76553d4dbb5f3c07acbcf00e))
* Codex round 2 findings (calculator crashes and maths, tab drops, pointer marks, float corners) ([e5d4eb9](https://github.com/raiseCatError/meowdisplay/commit/e5d4eb9962e32368a863e4c28026101f88edbf0d))
* Codex round 20 findings (menu bar beside the tabs stays inside its pane, exact width test) ([165b327](https://github.com/raiseCatError/meowdisplay/commit/165b3276834eb2adb59c2aab7b06942550c0c599))
* Codex round 21 findings (faded calculator button leaves accessibility, titles-only menu bar footprint) ([8be9d7f](https://github.com/raiseCatError/meowdisplay/commit/8be9d7fa6d7b33450f242064c80d038fff38306a))
* Codex round 24 findings (slide from the drawn strip, peek inside its target, per-touch cancel, live footprint, VoiceOver move, covered strip moves) ([e6d100c](https://github.com/raiseCatError/meowdisplay/commit/e6d100c0b7f94cf74e3ebabd192c7546fc48deed))
* Codex round 25 findings (slide origin fixed at touch start, VoiceOver move steps past controls, unreachable strip comes back, live panel hidden while stashed) ([cbb8d6f](https://github.com/raiseCatError/meowdisplay/commit/cbb8d6f8e64e59382c8c4b0612059f27b20be124))
* Codex round 26 findings (Reduce Motion only fades, no reserved space without a strip, strip never animates across a control) ([fb78f66](https://github.com/raiseCatError/meowdisplay/commit/fb78f66f72310a4eb3e21bd8fc4687c56e88416f))
* Codex round 3 findings (rearrange blocks prompts, corner resize, tab-row drops, echo marks, calculator edge cases) ([6464bea](https://github.com/raiseCatError/meowdisplay/commit/6464beadf48ae2f63ba5b39a4b0851e9563b4534))
* Codex round 4 findings (keypad repeats and sign, notes factorials and commas, drop band, echo seed, float corners) ([b307979](https://github.com/raiseCatError/meowdisplay/commit/b307979551ccce4b160c4e89ddd1342d1bd5a3e9))
* Codex round 5 findings (calculator history in short windows, notes clipping and copy, units with digits, float top edge, locale decimals) ([08289e1](https://github.com/raiseCatError/meowdisplay/commit/08289e1d67068aad1d5666a512335974b2811a88))
* Codex round 6 findings (notes speed, percent answers, decimal commas, pane tabs, split ratios, Trackpad focus) ([c8d0517](https://github.com/raiseCatError/meowdisplay/commit/c8d0517b54787ceec84c592cdc311dd26eee4477))
* Codex round 8 findings (input handoffs, stash strip, iPad lanes, notes numbers) ([7034b66](https://github.com/raiseCatError/meowdisplay/commit/7034b662b6425bd9505abf2b189d8fce6b0a434e))
* Codex round 9 findings (rearrange teardown, notes focus, stash obstacles, launcher placement, prose commas) ([dcc127c](https://github.com/raiseCatError/meowdisplay/commit/dcc127cec892ccf304682e412502a4c688dbb81e))
* **concurrency:** mark main-thread-only AppKit and UIKit helpers @MainActor ([b627b46](https://github.com/raiseCatError/meowdisplay/commit/b627b467d0e34a10fbdfd04bc382e96fc210f6f6))
* **concurrency:** mark main-thread-only AppKit and UIKit helpers @MainActor ([#257](https://github.com/raiseCatError/meowdisplay/issues/257)) ([da4fa30](https://github.com/raiseCatError/meowdisplay/commit/da4fa3053ff57f6588232fa6197af6c5527f9f95))
* **connect:** prefer the local route over a saved remote address ([598d236](https://github.com/raiseCatError/meowdisplay/commit/598d236b091760ba9c86eb25a0a44cc8f7ee4d9b))
* **controls:** iPad-style controls on roomy iPhone Duo windows, reachable compact controls ([7c757d3](https://github.com/raiseCatError/meowdisplay/commit/7c757d33a51cd47a901393a6cd668c9d79160b50))
* **controls:** keep the compact tray clear of a fold ([9a0d1cc](https://github.com/raiseCatError/meowdisplay/commit/9a0d1cc53280ed7b57af0d321d597ee67cf4ddad))
* **controls:** release canceled arrow holds before another repeat ([50e1cfe](https://github.com/raiseCatError/meowdisplay/commit/50e1cfe3b5218a07b680e0123291c2ee686919f6))
* **cursor:** keep receiver input on its display; View Only shows the real cursor ([17a7436](https://github.com/raiseCatError/meowdisplay/commit/17a7436452b6ffec5690fee4f82edc9dba570cf0))
* **demo:** the calculator and pane menus keep clear of the demo's chrome ([ebf2e56](https://github.com/raiseCatError/meowdisplay/commit/ebf2e56cdc51c4509a91f2d921f55717864c5ffd))
* **diagnostics:** attribute Metal presentation to its frame generation ([de16eb3](https://github.com/raiseCatError/meowdisplay/commit/de16eb3625f5a3cafd0fbf2f292e128cbcbab3af))
* **diagnostics:** complete a full window before a generation change clears it ([2074e71](https://github.com/raiseCatError/meowdisplay/commit/2074e712c7d1da8473d8985378018f44c37264b0))
* **diagnostics:** no freeze across an off period, peer expiry, cheap switch, stale replay PTS, Lab reader reset ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([41c4ce3](https://github.com/raiseCatError/meowdisplay/commit/41c4ce3c9bf86e4e96e3bb3a51a34063f5f435e7))
* **diagnostics:** number windows, keep data across silence, honest jitter, frame-ID and classifier evidence ([32229ec](https://github.com/raiseCatError/meowdisplay/commit/32229ec5d3690a3cc0e80f31366d36e9278b5481))
* distinguish Mission Control from unavailable windows ([1bd2610](https://github.com/raiseCatError/meowdisplay/commit/1bd261096b2239c859beffc024375493ddd1b4a2))
* **extend:** declare a realistic physical size for the virtual display ([157248d](https://github.com/raiseCatError/meowdisplay/commit/157248d5a04d7b6e3b0a8d1e780f9e7d7d39d892))
* **files:** a received file name ending in the largest integer no longer overflows the rename counter ([57fd81b](https://github.com/raiseCatError/meowdisplay/commit/57fd81b4d2e67e970117558367f8b9f25ef560c1))
* **files:** an upload name ending in the largest integer no longer overflows the rename counter ([c130aaf](https://github.com/raiseCatError/meowdisplay/commit/c130aafb1ff96c5e1ea5ed4873e8356faa871d4b))
* **files:** check the rename counter's limit before counting up ([7f047c4](https://github.com/raiseCatError/meowdisplay/commit/7f047c4285d23e7933b4f2b30adcd3f72c9d91c8))
* include diagnostic privacy clock prerequisite at its first use ([f576ee7](https://github.com/raiseCatError/meowdisplay/commit/f576ee73b50a5b0f8bd7bca2720293aff986b671))
* **input:** route Apple Trackpad deltas in desktop points ([13402bb](https://github.com/raiseCatError/meowdisplay/commit/13402bb750e019a0684bce363d864e3b994dae6b))
* integrate cable evidence and audio recovery retries ([0e745ab](https://github.com/raiseCatError/meowdisplay/commit/0e745ab0864efd1939a61cb5b29e476fd6aca087))
* integrate gated closed-lid ownership and ordinary Quit ([61b8f87](https://github.com/raiseCatError/meowdisplay/commit/61b8f87e007501c84586f4d528c90484d4ce77d7))
* integrate receiver input and adaptive UI follow-ups ([c18aa2c](https://github.com/raiseCatError/meowdisplay/commit/c18aa2c3904fc31f3b3cc009d2fc5c4e34a96839))
* integrate session input gates and connection feedback ([8503df5](https://github.com/raiseCatError/meowdisplay/commit/8503df528b9a068983e9f137935283dba4f087d3))
* **ios:** clear the landscape function tray near a notch ([6bb95a4](https://github.com/raiseCatError/meowdisplay/commit/6bb95a488c96761601bccf3534dbbca452779797))
* **ios:** make Move View unavailable in Window view ([#92](https://github.com/raiseCatError/meowdisplay/issues/92)) ([06cd697](https://github.com/raiseCatError/meowdisplay/commit/06cd697af39b0ee7b4332e83063afb7e6e72eaa9))
* **ios:** make the off-screen cursor indicator opt-in ([168e56e](https://github.com/raiseCatError/meowdisplay/commit/168e56e90d53d7fe569926088a1789e5cce41d59))
* **ios:** refine Trackpad scrolling and Stage Peek ([8501850](https://github.com/raiseCatError/meowdisplay/commit/85018507d8c6ebfe2464b2e242a3ccb47d1caeb4))
* **ios:** restore receiver chrome around edge scrolling ([a06da9d](https://github.com/raiseCatError/meowdisplay/commit/a06da9dcaae897096741e37502bf925bb0759f72))
* **ios:** select Mirror sources directly from Stage Peek ([ca4168e](https://github.com/raiseCatError/meowdisplay/commit/ca4168e9f6de45e62da935daa7975e64dae16c07))
* **ios:** Stage Peek buttons, Video is off and Settings pickers adapt to text size and narrow windows ([#121](https://github.com/raiseCatError/meowdisplay/issues/121)) ([cb98144](https://github.com/raiseCatError/meowdisplay/commit/cb9814485d85186de42941cec3536bab726e9738))
* **ios:** the asleep cover's Back to Home hides a shown lock screen too ([11eeafe](https://github.com/raiseCatError/meowdisplay/commit/11eeafe7c24fa24bb9344d2d155900eac7dbca35))
* **ios:** the asleep cover's Back to Home hides a shown lock screen too ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([dcf8536](https://github.com/raiseCatError/meowdisplay/commit/dcf8536a5013a2bc0f525ccea83b7105335f225a))
* keep desktop input aligned across capture transitions ([8c10755](https://github.com/raiseCatError/meowdisplay/commit/8c107556cddf7fe32a5b20037a64bb7550084678))
* **known-devices:** offer Connect Now only where the tap replaces the attempt ([b2aedb1](https://github.com/raiseCatError/meowdisplay/commit/b2aedb13e8f461a1512c64f5d94e8fec779e64ab))
* let the live Overview pane zoom and pan freely ([dfb555c](https://github.com/raiseCatError/meowdisplay/commit/dfb555c3eb92b85f820ba4d03cc150ae02260020))
* **lock-screen:** deliver a fresh lock screen picture while locked ([307a2f6](https://github.com/raiseCatError/meowdisplay/commit/307a2f6fa38d922b23ea0af0c8b9b09a7b466a1d))
* **lock-screen:** deliver a fresh lock screen picture while locked ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([f6ea02f](https://github.com/raiseCatError/meowdisplay/commit/f6ea02fe50acc7b3876e5a65df161c1c071e56b0))
* **lock-screen:** keep view-driven recovery out of Mirror startup ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([73d705e](https://github.com/raiseCatError/meowdisplay/commit/73d705e5206e9af048fcf2b85d8a288e94110631))
* **lock-screen:** let a waiting Show Lock Screen time out or be cancelled ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([0209a7a](https://github.com/raiseCatError/meowdisplay/commit/0209a7a057918a24c32504af8847062ee426d14d))
* **lock-screen:** tell a newly admitted connection the Mac is locked ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([7f8e5e0](https://github.com/raiseCatError/meowdisplay/commit/7f8e5e0965cd52af9fb857f76c1ece031c0fbfd3))
* **mac:** an unscoped link-local cable address keeps its place among probe dials ([#291](https://github.com/raiseCatError/meowdisplay/issues/291)) ([183220b](https://github.com/raiseCatError/meowdisplay/commit/183220bc106baacab4770b0cca1da75a055387e9))
* **mac:** bound receiver scroll, Pencil pressure and clipboard counters ([ff49bec](https://github.com/raiseCatError/meowdisplay/commit/ff49beca241c074ef07b40c0ebe978d16b6e8ccb))
* **mac:** bound the numbers a receiver sends (hello display size, scroll, Pencil pressure, clipboard counters) ([e6aa8cf](https://github.com/raiseCatError/meowdisplay/commit/e6aa8cf13954a33247e201abdaf8a8123b3c9bee))
* **mac:** clarify physical pairing approval guidance ([7e502d6](https://github.com/raiseCatError/meowdisplay/commit/7e502d6c828c174f503e636c41d943e15893ea22))
* **mac:** closed-lid review follow-ups: clean-Mac pmset output, boot-scoped ownership, never Off while disabled, safer quit ([76cbc05](https://github.com/raiseCatError/meowdisplay/commit/76cbc0521adae0df16106e97a83404370bfe66f8))
* **mac:** explain refused pairing approval ([1845a0f](https://github.com/raiseCatError/meowdisplay/commit/1845a0f0dc62d95a7e8fad9b9ea110e64cef9e4d))
* **mac:** isolate the extended display readiness check ([e94c1af](https://github.com/raiseCatError/meowdisplay/commit/e94c1affc0cfd07b92ef3ff35eec6c16b4fe2580))
* **mac:** log Bonjour browser state changes ([4ea5cd8](https://github.com/raiseCatError/meowdisplay/commit/4ea5cd8203ca2da23a608038eaaf044e3513687d))
* **mac:** log Bonjour browser state changes ([#263](https://github.com/raiseCatError/meowdisplay/issues/263)) ([f99c143](https://github.com/raiseCatError/meowdisplay/commit/f99c143e8ee0863be60f8669b7845b50a82d147b))
* **mac:** recheck desktop privacy before deferred window actions ([4e583fa](https://github.com/raiseCatError/meowdisplay/commit/4e583fa059af4380e0a27463de83dcd8a6801315))
* **mac:** refuse a hello whose display no device has; make sizing math total ([184b633](https://github.com/raiseCatError/meowdisplay/commit/184b63305ef43456167fda11f72ec79099bebff0))
* **mac:** show Direct Cable for a Thunderbolt Mac-to-Mac session ([#291](https://github.com/raiseCatError/meowdisplay/issues/291)) ([62dab88](https://github.com/raiseCatError/meowdisplay/commit/62dab88ca4032c31df439715fea88d0b766a97d8))
* **mac:** wait for closed-lid authorization before ordinary Quit ([f99e26b](https://github.com/raiseCatError/meowdisplay/commit/f99e26b41baf89a1b5977128f6781e250b733f1a))
* **mac:** without a scoped remote, every path interface must be a cable interface ([#291](https://github.com/raiseCatError/meowdisplay/issues/291)) ([61c5078](https://github.com/raiseCatError/meowdisplay/commit/61c507801ac385e61b3978db81753054230fb255))
* **mac:** word the Mac-to-Mac Thunderbolt route as Thunderbolt, not Direct Cable ([f38f1fa](https://github.com/raiseCatError/meowdisplay/commit/f38f1fa26f6bbdf95bf0c871f68bf8fbbb6fe33f))
* **mirror:** start Mirror once when the display returns ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([cdc9548](https://github.com/raiseCatError/meowdisplay/commit/cdc9548689414bc3c81bdc55d7af33957bbe80de))
* **mirror:** wait for a waking display before offering Extend ([04f461b](https://github.com/raiseCatError/meowdisplay/commit/04f461b02c81ca528f6439d92c9cbf87f769263e))
* **mirror:** wait for a waking display before offering Extend ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([b7d3189](https://github.com/raiseCatError/meowdisplay/commit/b7d31894de9015f8391780982c6fc0d1813d9676))
* **one-tap:** a step due while the app resigns active stops before SwiftUI closes input ([ef08f17](https://github.com/raiseCatError/meowdisplay/commit/ef08f171f21320a592c7b2bf3ea0ae50974cb5e2))
* **open-fullscreen:** Exit before Window view is confirmed returns to Mirror or Extend ([3ca6165](https://github.com/raiseCatError/meowdisplay/commit/3ca61652e21ebd50eaab7aca6f6f500de3b6193a))
* **overview:** a tap on a placeholder tile does not close the gallery ([5641ea9](https://github.com/raiseCatError/meowdisplay/commit/5641ea9a2f7e30e764f7b1475e3fdfeedf26939f))
* **overview:** allow another display arrangement after Keep ([6966d8f](https://github.com/raiseCatError/meowdisplay/commit/6966d8fe932ea26d61200dc83a733dd324272bc7))
* **overview:** capture the visible region at deep zoom ([2f14ee2](https://github.com/raiseCatError/meowdisplay/commit/2f14ee2964f858ec6298e6d371a6ae1c748a2ffe))
* **overview:** identify experimental display views as Beta ([b5d7f9d](https://github.com/raiseCatError/meowdisplay/commit/b5d7f9dcdc327d82ba40b799f5158e1771c28791))
* **overview:** keep display actions compact ([d4daff5](https://github.com/raiseCatError/meowdisplay/commit/d4daff58bf979fb706bbbfda3825a75af2677758))
* **overview:** keep the visible controls at tap-target size ([2bb443b](https://github.com/raiseCatError/meowdisplay/commit/2bb443be4a7f93753caa4e383ca94d96411b7de9))
* **overview:** one Displays header with Overview and Arrange; display scale from the environment, not UIScreen.main ([fadb9cb](https://github.com/raiseCatError/meowdisplay/commit/fadb9cbcc0b30857f0e3f7369065657a4c1a1f8f))
* **overview:** remove the Move Cursor Here button ([176dd90](https://github.com/raiseCatError/meowdisplay/commit/176dd90485c6c7a77034a15bf962aba609e9edc8))
* **overview:** request sharper stills when zoomed in ([90f1c9a](https://github.com/raiseCatError/meowdisplay/commit/90f1c9a2f4f5a29c7220c2e93bcb44929c410c4c))
* **overview:** toolbar and action bar split around an iPhone Duo fold ([68bbed7](https://github.com/raiseCatError/meowdisplay/commit/68bbed740f6ccc8c35be2c9b69c15a2faa778425))
* **pairing:** refusal note no longer coaches another press; announce it once ([f6b8926](https://github.com/raiseCatError/meowdisplay/commit/f6b8926443add3209fe219839a0c16665d7c7ea9))
* pass roomy keypad size after Duo integration ([a9e1098](https://github.com/raiseCatError/meowdisplay/commit/a9e1098ac3bbb4abda2d1e6f5c5cf094a4ef2f92))
* pass roomy modifier-strip key size after Duo integration ([9d416ff](https://github.com/raiseCatError/meowdisplay/commit/9d416ff557c3c7e1fce84ff5b5ce7a19bd694de1))
* **perf-lab:** keep each receiver window once and only if it began in the trial ([e3dce3e](https://github.com/raiseCatError/meowdisplay/commit/e3dce3e2c722f8da701eef6ed027054eb4c55e5d))
* **perf-lab:** prove receiver windows began before the trial ended, detect sender recorder changes ([34cddf9](https://github.com/raiseCatError/meowdisplay/commit/34cddf9b19b12121a6201dabbdd1375faeba8d26))
* **perf-lab:** refuse non-finite measurements before reporting ([2be7bff](https://github.com/raiseCatError/meowdisplay/commit/2be7bff82d3134a379f48e2b8acd101bf5035d64))
* **perf-lab:** refuse non-regular files, bound bundle size, check complete trials ([a214967](https://github.com/raiseCatError/meowdisplay/commit/a2149671778528818d03f5d7beeff72d6ce95dd0))
* **perf-lab:** tool enforces minimum trials, lints values, exits 2 on bad bundles ([9c09869](https://github.com/raiseCatError/meowdisplay/commit/9c09869fb46c81340d4e5e35c8105e6aefd58993))
* preserve typed cursor placement at Overview integration ([a726698](https://github.com/raiseCatError/meowdisplay/commit/a726698829ebbbbfb2f70b52ca1958df9a1210b9))
* **privacy:** keep systemUptime out of code compiled into iOS ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([bea49ea](https://github.com/raiseCatError/meowdisplay/commit/bea49eaea3a21068d79093e7e14969450d50f391))
* QA round 4 (rearrange sheet, calculator stashing and placement, Codex round 7) ([f1a96e2](https://github.com/raiseCatError/meowdisplay/commit/f1a96e22c0bae71fe5a292cb1fbea816d5988aef))
* **rearrange:** own landscape order, palettes in place, every modifier, tray bounds, no stuck drags ([a4bcf95](https://github.com/raiseCatError/meowdisplay/commit/a4bcf95e6e0721c1d26ff746d5a98be90c2b75c1))
* **rearrange:** stand the tray preview up in landscape on iPhone ([f626470](https://github.com/raiseCatError/meowdisplay/commit/f6264700854c9ff86dc8762a57b3235228bac565))
* **rearrange:** the palette editor link is a live button, not a greyed row in the editing list ([566d191](https://github.com/raiseCatError/meowdisplay/commit/566d1911ada3b419076d3661bb9befac1afbd7bc))
* **receiver:** Auto-hidden controls leave the accessibility tree ([c790fc1](https://github.com/raiseCatError/meowdisplay/commit/c790fc1962c4909666fd4c4c7ab3e8445eb58770))
* **receiver:** Back to Home on the locked cover before the first picture ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([74a4148](https://github.com/raiseCatError/meowdisplay/commit/74a41484752ea19028781abb8b2cd5387f922014))
* **receiver:** drop audio configs with an unusable channel count ([c78f573](https://github.com/raiseCatError/meowdisplay/commit/c78f57363be40cd57fd507803f6a0477df46b7a3))
* **receiver:** drop audio configs with an unusable sample rate ([81f92be](https://github.com/raiseCatError/meowdisplay/commit/81f92be0fbf23cf4386cc1a498abf7a4ea994323))
* **receiver:** drop empty audio payloads before the unsafe copy ([71c5b43](https://github.com/raiseCatError/meowdisplay/commit/71c5b43c326bce1588dc158cbc0d855c99af035c))
* **receiver:** offer Request Control and video state without a failed touch ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([c93036a](https://github.com/raiseCatError/meowdisplay/commit/c93036a0cd2f3f46d86d28850193a1a787ec8e9f))
* **receiver:** offer Request Control and video state without a failed touch ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([f8a6d27](https://github.com/raiseCatError/meowdisplay/commit/f8a6d27082f7ded44072f06581d707cbf628113b))
* **receiver:** rebuild the PCM engine when the decoded audio format changes ([7af18c8](https://github.com/raiseCatError/meowdisplay/commit/7af18c83b6bf6c1abc2b24aa4ce806f29fa19a93))
* **receiver:** reject unusable audio sample rates before applying configs ([c4518ed](https://github.com/raiseCatError/meowdisplay/commit/c4518ed42312c50e1a7800cb1c5d9e75437eeb5e))
* **receiver:** request a keyframe when Resync drops delayed frames before decode ([ad99180](https://github.com/raiseCatError/meowdisplay/commit/ad99180330fc6e1f85d792923112c20efbe8ef34))
* **receiver:** restore tap clicks, stable menu disclosure and fitted control faces (QA 9000082) ([74ce359](https://github.com/raiseCatError/meowdisplay/commit/74ce359e3f31849cdb191a6cd8e55a07a8dbbc2a))
* **receiver:** retry the stale-frame keyframe request when the throttle window closes ([92e50ea](https://github.com/raiseCatError/meowdisplay/commit/92e50ead11762dc403e3a44ad29f8c66c966f2b2))
* **receiver:** stage audio format and Resync recovery safeguards ([51a3685](https://github.com/raiseCatError/meowdisplay/commit/51a3685cc6141cc9c4fb63ac81be5dbb93df07be))
* **receiver:** the iPhone tray leaves the tree while auto-hidden ([901bf90](https://github.com/raiseCatError/meowdisplay/commit/901bf90df67f1c68f26e9c02c5f73c6cb4759622))
* **receiver:** VoiceOver follows Auto-hide instead of lagging one state behind ([675e1eb](https://github.com/raiseCatError/meowdisplay/commit/675e1eb2f3e48c7588eec24583c62ecdc2469b91))
* **release:** compare draft asset names with deterministic collation ([ac7a3f1](https://github.com/raiseCatError/meowdisplay/commit/ac7a3f113722b0fefe1c002773c76f807014cd88))
* restore independent display views and local drag removal ([dc01ff8](https://github.com/raiseCatError/meowdisplay/commit/dc01ff8ca814b2b4c0056e3cded05ac61a7a6b81))
* restore Trackpad dots and make the display guide optional ([c71e10a](https://github.com/raiseCatError/meowdisplay/commit/c71e10ab5b07c97fae255e7ce1c5e6068c80f8be))
* retain checkpoint occlusion and integration regressions ([4232c86](https://github.com/raiseCatError/meowdisplay/commit/4232c86519984c994a3e56379065a7e0843e85d5))
* retain one early application-active input gate wiring ([4b2837e](https://github.com/raiseCatError/meowdisplay/commit/4b2837e7e2508e63cb82c8491680d2552b7c6b63))
* separate Video Off Trackpad from the receiver workspace ([ff41319](https://github.com/raiseCatError/meowdisplay/commit/ff41319cd7669fbc062b9fef16dd92a07685a63e))
* **sleep:** only an explicitly requested session wakes the Mac at start ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([135cf42](https://github.com/raiseCatError/meowdisplay/commit/135cf42fc2a2b476b5140e9f9667d08cf05d20ab))
* **sleep:** send the display sleep snapshot on every admission ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([c3d557b](https://github.com/raiseCatError/meowdisplay/commit/c3d557b3db7af617b65325c5929b19331c839fe0))
* **sleep:** show the asleep cover, with Back to Home, before the first picture ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([0a61023](https://github.com/raiseCatError/meowdisplay/commit/0a61023372722229afb800ce307d549b2d9c1f73))
* **stage-peek:** All Apps covers the peek instead of sitting on it ([0f03bea](https://github.com/raiseCatError/meowdisplay/commit/0f03bea8faa38bdc8407e59262800a48b5cba8c8))
* **stage-peek:** All Apps replaces the apps bar and gallery while open ([bacf04d](https://github.com/raiseCatError/meowdisplay/commit/bacf04d853b2a44b1a6b3b8b71366ad570cd400a))
* **stage-peek:** All Apps replaces the whole peek while open ([e6ebfd5](https://github.com/raiseCatError/meowdisplay/commit/e6ebfd51d30e4481715ea063c45d8548e7c400fa))
* **stage-peek:** hide scrolled apps bar and gallery cells under All Apps ([c853ac2](https://github.com/raiseCatError/meowdisplay/commit/c853ac2ad981a7312da848c776d64934b1cf2697))
* **stage-peek:** keep the overview and arrangement editor open through a resize ([9749d15](https://github.com/raiseCatError/meowdisplay/commit/9749d153410d93d24ed297cff390f480a1a65f30))
* **stage-peek:** lay the gallery out to the width it actually has ([fdd0f7b](https://github.com/raiseCatError/meowdisplay/commit/fdd0f7bb8c68e53b63319d7380203de8b98232f3))
* **stage-peek:** no Request Control under the peek's buttons; grid edges ([fb0f9cc](https://github.com/raiseCatError/meowdisplay/commit/fb0f9ccfd8869e60d45e483a4aded7e628d6e5d7))
* **stage-peek:** restore listed windows without switching display mode ([107a1ad](https://github.com/raiseCatError/meowdisplay/commit/107a1ad9162f19e3ca7e89a73da71d66f8cd314a))
* **stage-peek:** short Compact Dock bands keep the card clear and its neighbours visible ([#130](https://github.com/raiseCatError/meowdisplay/issues/130)) ([2296269](https://github.com/raiseCatError/meowdisplay/commit/22962695c2c50e9179335f67db65cdd1617f8437))
* **stage-peek:** show minimized window actions in every layout ([8c8ef37](https://github.com/raiseCatError/meowdisplay/commit/8c8ef37cb4b3b061bb1b9385c0652478d46b28b3))
* **stage-peek:** wire the Displays tab action to its gallery ([2d7ac27](https://github.com/raiseCatError/meowdisplay/commit/2d7ac2759437da7777465a8535cabd891fda7c3c))
* **streaming:** bound peer numbers, rate-limit data-policy restarts, geometry before adaptive restarts ([#123](https://github.com/raiseCatError/meowdisplay/issues/123)) ([9e486e3](https://github.com/raiseCatError/meowdisplay/commit/9e486e34ae9d5150420cddd1dc1940e2dbe9b91c))
* **trackpad:** use the receiver Window-mode state ([a0ef6b4](https://github.com/raiseCatError/meowdisplay/commit/a0ef6b4061e8fc6c9896a358e1b2992d46e0aad7))
* **transport:** keep cable candidates inside the addrs and probe caps ([bbf8af7](https://github.com/raiseCatError/meowdisplay/commit/bbf8af7d1d0ef5391c63997cf93308bc7eb435ef))
* **ui:** demo toolbar clears the controls; Displays header doesn't wrap ([1dedf8c](https://github.com/raiseCatError/meowdisplay/commit/1dedf8cc60aefe2023eebef222c0486d5bd0fb95))
* **usb:** end USBTLSBridge.start() when cancelled before the listener is ready ([7a5784a](https://github.com/raiseCatError/meowdisplay/commit/7a5784a103fb2c5489867818422bc23a5a871f75))
* **usb:** starting the USB bridge always finishes when it is cancelled mid-start ([129022b](https://github.com/raiseCatError/meowdisplay/commit/129022b594c2656e7b64824d3ff6668340fb7159))
* **wake-connect:** ask the Mac to dial again after a dropped session ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([cae54bb](https://github.com/raiseCatError/meowdisplay/commit/cae54bb4c3cac3700aace6be5ce97639b1e01b3e))
* **wake-connect:** end the attempt on the loss reason, not the stage ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([9a9eafd](https://github.com/raiseCatError/meowdisplay/commit/9a9eafd66aabb9e123abd06b9ba5d31532a765d9))
* **wake-connect:** end the attempt when this device disconnects its session ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([b7d41e6](https://github.com/raiseCatError/meowdisplay/commit/b7d41e64007eb904ab8c0df3be91ccaeeeadb4ae))
* **wake-connect:** say when no wake packet can be sent ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([aaf9178](https://github.com/raiseCatError/meowdisplay/commit/aaf9178e4144b566a2148a31f9071e569101478a))
* **wake-connect:** send the wake request when the peer identity arrives after the session ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([61fd8e3](https://github.com/raiseCatError/meowdisplay/commit/61fd8e379b4881e6347c6d462c3fb6568dbed253))
* **whats-new:** an opening session question only delays the launch offer; Mac keeps focus when asked for ([220dd13](https://github.com/raiseCatError/meowdisplay/commit/220dd13e2ac9146de403f90e53d5cdda08ce081e))
* **whats-new:** Auto-Connect no longer closes it; a shorter, native presentation; Display Scaling ([504bb52](https://github.com/raiseCatError/meowdisplay/commit/504bb52be870fa94e9fe83bb290b0d1a7328cf58))
* **whats-new:** build the Mac Receiver (macOS 12): flat tile where Color.gradient is unavailable ([2444587](https://github.com/raiseCatError/meowdisplay/commit/244458795ca7a4497ec7f8b321e87eb1eb117002))
* **whats-new:** decide at launch on iOS, before anything marks the device as used ([0af90eb](https://github.com/raiseCatError/meowdisplay/commit/0af90eb09ee25f50b7a777c62eceb25fb24db488))
* **whats-new:** review follow-ups for the Auto-Connect change ([8f9e653](https://github.com/raiseCatError/meowdisplay/commit/8f9e6530a59edfcb74cec1d74c7f613e084c440c))
* **whats-new:** step aside for a pairing or an invitation, not only a session; round 7 QA notes ([64d687f](https://github.com/raiseCatError/meowdisplay/commit/64d687ff043c76efb692f8e01d18191c1b673592))
* **window-mode:** a lone pane keeps an accessibility frame; scheme test plans count as target files ([e5a7bd6](https://github.com/raiseCatError/meowdisplay/commit/e5a7bd6a021eb02f00d08282de196cfd2dde83b8))
* **window-mode:** apply pane capture retunes one at a time and only count accepted ones ([306d6a8](https://github.com/raiseCatError/meowdisplay/commit/306d6a8eb39de50c48607070d6ef67b7fce303ce))
* **window-mode:** apply pane capture retunes one at a time and only count accepted ones ([#256](https://github.com/raiseCatError/meowdisplay/issues/256)) ([6ab6810](https://github.com/raiseCatError/meowdisplay/commit/6ab68104f6eff9af96007014e3709ba2e494eaf4))
* **window-mode:** count every accepted pane retune, coalesced ones included ([#256](https://github.com/raiseCatError/meowdisplay/issues/256)) ([957c913](https://github.com/raiseCatError/meowdisplay/commit/957c913cb0a4780a3dc1464d73c4ce1da1283cac))
* **window-mode:** float close dot on the selected float's corner; title pill never moves ([493c5c4](https://github.com/raiseCatError/meowdisplay/commit/493c5c466649b752e88a63f98b7608edd8bccf37))
* **window-mode:** freeform floats, reachable pane tabs and a live Trackpad cursor ([b10509c](https://github.com/raiseCatError/meowdisplay/commit/b10509ce440e48ee64a76b80c98497f00010ba0b))
* **window-mode:** let the waiting start build the carrier after its wake ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([ab5df39](https://github.com/raiseCatError/meowdisplay/commit/ab5df39bf806de662371d6bac94081fc95cd81de))
* **window-mode:** pane menu chevron on the pane's right edge; workspace controls fade with the tray ([ed208be](https://github.com/raiseCatError/meowdisplay/commit/ed208be639a606e65079b15fba737dc5bfa79cd7))
* **window-mode:** wait for a waking display before failing Window mode ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([27d4669](https://github.com/raiseCatError/meowdisplay/commit/27d46691517d0804bbbe03f825759c9a8da24e62))
* **window:** no capture recovery while a Window start waits for its display ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([2a0409d](https://github.com/raiseCatError/meowdisplay/commit/2a0409d1e6bb0a84a214ec6797ef1756a4f08e12))
* **window:** release the carrier hold on every exit and follow a superseded readiness wait ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([22e2888](https://github.com/raiseCatError/meowdisplay/commit/22e28883a4a94df3afe838a165d15ab1a492e5fe))
* **window:** run a deferred re-admission reconcile when the start ends; re-admissions never carry manual intent ([#255](https://github.com/raiseCatError/meowdisplay/issues/255)) ([1f87dbf](https://github.com/raiseCatError/meowdisplay/commit/1f87dbff85b703f3967e0ca88e8c4d15b080ac06))
* **workspace:** add the live Overview tab from Displays ([86ae765](https://github.com/raiseCatError/meowdisplay/commit/86ae7658a932ea528ffc4f21a8e19c9815fec54b))
* **workspace:** request control before showing minimized windows ([933163b](https://github.com/raiseCatError/meowdisplay/commit/933163b10414f697403b93ef5f048b484ea6a185))
* **workspace:** retain Overview alongside existing tabs ([5e541c2](https://github.com/raiseCatError/meowdisplay/commit/5e541c2b74ef72bdfba9f72e877d7db5489803ae))
* **workspace:** support the Mac Receiver deployment target ([d4fd946](https://github.com/raiseCatError/meowdisplay/commit/d4fd946b780c3cd27cdf310f736169c5402d8c34))
* **workspace:** withdraw cancelled restore consent ([1351b33](https://github.com/raiseCatError/meowdisplay/commit/1351b33415a42e030c8ce8d7f23d7f847719a985))


### Performance Improvements

* **calculator:** compile notes phrase patterns once; reuse unchanged sheets ([7292180](https://github.com/raiseCatError/meowdisplay/commit/729218018d9016c0b25d33ccce0640533f4c1089))


### Reverts

* **calculator:** launcher placement by offset; diagnose the Duo tap instead ([a21038e](https://github.com/raiseCatError/meowdisplay/commit/a21038e0f8337f72f29f7924af2a0939d9abb858))
* **rearrange:** keep the horizontal tray preview in both orientations ([e422d74](https://github.com/raiseCatError/meowdisplay/commit/e422d74c51374624f125ab8806add040f6aeafdd))

## [2.1.0](https://github.com/raiseCatError/meowdisplay/compare/v2.0.0...v2.1.0) (2026-11-09)


### Features

* **controls:** give the arrow keypad its own Shift, Option and Command ([e5871e3](https://github.com/raiseCatError/meowdisplay/commit/e5871e32009fff9b1f5100b2da1e7e0213d2c854))
* **controls:** Lock Mac asks for control first, also from Session Actions ([1d94401](https://github.com/raiseCatError/meowdisplay/commit/1d94401d8c54124a8e6e13ce06b11f758aa9efca))
* **ios:** add a built-in local calculator to the receiver ([24ae7c2](https://github.com/raiseCatError/meowdisplay/commit/24ae7c2751847092bacaf3c7123eb80015019ae7))
* **ios:** add an exact-decimal engine for a local calculator ([401f4c5](https://github.com/raiseCatError/meowdisplay/commit/401f4c57f3d40d31181be592cae55378a8ea2210)), closes [#182](https://github.com/raiseCatError/meowdisplay/issues/182)
* **ios:** add the local calculator to the receiver controls ([0cd02f6](https://github.com/raiseCatError/meowdisplay/commit/0cd02f624e9abb2f61af1ce1c6ee4b9959fbea17)), closes [#182](https://github.com/raiseCatError/meowdisplay/issues/182)
* **ios:** an Arrow Keys item in the keyboard companion bar ([c0e9492](https://github.com/raiseCatError/meowdisplay/commit/c0e94920f614f05de2acedb396f7971a77c5f2a7)), closes [#179](https://github.com/raiseCatError/meowdisplay/issues/179)
* **ios:** go back to Home while keeping the session connected ([#121](https://github.com/raiseCatError/meowdisplay/issues/121)) ([1de3984](https://github.com/raiseCatError/meowdisplay/commit/1de39846ba37592dc98728b024dca875cec0291e))
* **ios:** on-screen arrow keys with tap-to-open keypad and swipe presses ([366a3d0](https://github.com/raiseCatError/meowdisplay/commit/366a3d069f84a366b5ad72862ab8b45d076919b5)), closes [#179](https://github.com/raiseCatError/meowdisplay/issues/179)
* **ios:** prerequisites-first Remote Access setup and why a Connect over Remote failed ([c852b68](https://github.com/raiseCatError/meowdisplay/commit/c852b6825d2a9ca4425407c4674d176bcea0bd16)), closes [#95](https://github.com/raiseCatError/meowdisplay/issues/95)
* **ios:** quicker modifier shortcuts with a Hold Response setting ([0061913](https://github.com/raiseCatError/meowdisplay/commit/0061913eaa0c7130d47bce89ef067793e947cb05)), closes [#131](https://github.com/raiseCatError/meowdisplay/issues/131)
* **ios:** show the build number and a Rate MeowDisplay link in About ([48f2359](https://github.com/raiseCatError/meowdisplay/commit/48f2359bd308128eb25afb2063014bfe3ac74dc6))
* **ios:** touch and hold Settings for Session Actions (overlay) ([20bdbac](https://github.com/raiseCatError/meowdisplay/commit/20bdbace0f09907a674dd9adac9e9230cdf154b9))
* **ios:** touch and hold Settings to disconnect from the Mac ([8bc2de1](https://github.com/raiseCatError/meowdisplay/commit/8bc2de177d99609a0a0990c6019bd19a51fe27cb))
* **ios:** touch and hold Settings to open Session Actions ([eb2fe9b](https://github.com/raiseCatError/meowdisplay/commit/eb2fe9bcde891fe5447a3f0cdeb9db5878797257))
* **lock-screen:** Always Allow includes lock screen control; an explicit off stays ([f884690](https://github.com/raiseCatError/meowdisplay/commit/f8846903cab19002015182ef098983949868b83c))
* **lock-screen:** secure key input, tagged input, Ask handoff, recovery ([73db714](https://github.com/raiseCatError/meowdisplay/commit/73db7147d29a48e1ab5def00c61371ec09e26fde))
* **lock-screen:** show the Mac's lock screen from the iPad ([131c993](https://github.com/raiseCatError/meowdisplay/commit/131c993ab00872463d4e51556a06bab8ebef4d43))
* **lock-screen:** tag touches and clicks; refused presses reported as clicks ([1f0424b](https://github.com/raiseCatError/meowdisplay/commit/1f0424ba8e2e2743e7027a552e234b5a4e1a3d13))
* **lock-screen:** trusted devices can operate the Mac's own lock screen ([8a5c351](https://github.com/raiseCatError/meowdisplay/commit/8a5c351df5b1ab7aa701a2e546f73af89ff3b3da))
* **mac:** menu-bar icon drawn from the MeowDisplay mark ([5d269d4](https://github.com/raiseCatError/meowdisplay/commit/5d269d421aa9f5610b0e702654ed0e43a21b356d))
* **mac:** new installs start as Dock & Menu Bar ([2276188](https://github.com/raiseCatError/meowdisplay/commit/2276188a670f068ff42d2afe2845eb6839562e40))
* **protocol:** let a key ask for exactly its own modifiers ([77a8dfd](https://github.com/raiseCatError/meowdisplay/commit/77a8dfdd5ef9870ca6e2664a2b3fc644d6ecd9df))
* **receiver:** add pane fullscreen shortcut and drag-to-remove ([79f35aa](https://github.com/raiseCatError/meowdisplay/commit/79f35aa8b6ce57b5664285b0aec5ab0366364a56))
* **receiver:** make Normal the Stage Peek Dock default for new installs ([cb43a1a](https://github.com/raiseCatError/meowdisplay/commit/cb43a1adba35bb5cc55cb2f7e3f754aac5384aa1))
* **receiver:** the Mac Receiver says the Mac is locked instead of going blank ([f2ff346](https://github.com/raiseCatError/meowdisplay/commit/f2ff3461faab56753e6d3a9904a867280c333135))
* **release:** exclude Android from a release with excludedPlatforms; per-run iOS submission authorization ([35a6f91](https://github.com/raiseCatError/meowdisplay/commit/35a6f91792ddb8833febca96608a78567305373f))
* Streaming Priority reads Latency, Balanced, Smoothness ([5b7fc2c](https://github.com/raiseCatError/meowdisplay/commit/5b7fc2c77a44f769b2e9e3fa3f086f32a89d140e))
* **window-mode:** a tucked float waits at its edge at full length ([f908de9](https://github.com/raiseCatError/meowdisplay/commit/f908de937d05083239dc893ed442fc53812f362c))
* **window-mode:** circle while dragging to switch Pane and Floating ([bf4bd63](https://github.com/raiseCatError/meowdisplay/commit/bf4bd63ac34540205fce0471451fd51cb2e83b15))
* **window-mode:** circling switches a drag in about a second ([b277d9f](https://github.com/raiseCatError/meowdisplay/commit/b277d9ff2ffd41f5b352e2ae52e658e4d81976d4))
* **window-mode:** Enable Floating Windows switch in Settings ▸ Controls ▸ Window Switcher ([542b432](https://github.com/raiseCatError/meowdisplay/commit/542b43201469375ac78ea1d33e78d2274452db15))
* **window-mode:** fill and restore a pane's real Mac window on request ([b43130b](https://github.com/raiseCatError/meowdisplay/commit/b43130b74164c5bda68b6014e58d3dc066a3727a))
* **window-mode:** Fill Window on Mac and Restore Previous Size on Mac in a float's On Your Mac menu ([62a7322](https://github.com/raiseCatError/meowdisplay/commit/62a732284d9c2330356fa5e673e2d015070651f7))
* **window-mode:** Fill Window on Mac and Restore Previous Size on Mac in the pane menu ([8b5c2bf](https://github.com/raiseCatError/meowdisplay/commit/8b5c2bf92d51a4b1dfa63f67e190db32c9e4980e))
* **window-mode:** floating panes model, Mac validation and wire ([54a7b24](https://github.com/raiseCatError/meowdisplay/commit/54a7b24b59258bbeaaf804074cfce1ee36e746f9))
* **window-mode:** floating windows on iPhone and iPad ([c8968b4](https://github.com/raiseCatError/meowdisplay/commit/c8968b4119860bc523fae4aef5e9a21d07e4f92a))
* **window-mode:** freeform float viewport drawn once while it moves ([4c0e806](https://github.com/raiseCatError/meowdisplay/commit/4c0e80676382b8963cd30f50fd8b89d191d1ff22))
* **window-mode:** Remove from This Device for a float being docked ([47ca38e](https://github.com/raiseCatError/meowdisplay/commit/47ca38e46098732cafdf9d60bfd2bb6c972d77bc))
* **window-mode:** throws tuck into the edge they reach, on any edge ([5126a65](https://github.com/raiseCatError/meowdisplay/commit/5126a6531cd692a3fda0dee837a7b6ec962437ac))
* **window-mode:** tucked floats wait as slivers you can peek at and pull out ([09cf9ae](https://github.com/raiseCatError/meowdisplay/commit/09cf9ae465bb31657f416bfb13ad95abe70c9e08))
* **window-mode:** tucked strips show their window after a reconnect ([940666f](https://github.com/raiseCatError/meowdisplay/commit/940666f05ca179831377fed66ffa03af47c4a242))
* **window-mode:** windows closed on the Mac leave the layout ([f323beb](https://github.com/raiseCatError/meowdisplay/commit/f323beb5ca3cd7762a00b418a125eae3bac0afbe))
* **window:** double-tap pane title for local fullscreen; drag a pane to Remove from Layout ([e1691ed](https://github.com/raiseCatError/meowdisplay/commit/e1691edf7d8d318381dfead7cc816d96b3c8e1a2)), closes [#120](https://github.com/raiseCatError/meowdisplay/issues/120)


### Bug Fixes

* **android:** show and accept nothing while the Mac is locked ([ce762ed](https://github.com/raiseCatError/meowdisplay/commit/ce762ed426b523b698b352738a6833ece5c45d7d))
* **ios:** drop a held tray touch when the controls move under it ([663c356](https://github.com/raiseCatError/meowdisplay/commit/663c3566224df6122dfd20a8be3619d0db1af066)), closes [#131](https://github.com/raiseCatError/meowdisplay/issues/131)
* **ios:** drop the Settings long-press menu while a shortcut palette is open ([f83df68](https://github.com/raiseCatError/meowdisplay/commit/f83df681911614d34a3fd0a006e4173e6fb3d5f1))
* **ios:** keep centred prompts off an iPhone Duo fold ([4236010](https://github.com/raiseCatError/meowdisplay/commit/42360105bf6510ead168e87e776f724beb25a0b2)), closes [#99](https://github.com/raiseCatError/meowdisplay/issues/99)
* **ios:** keep Demo Mode controls off an iPhone Duo fold ([418370a](https://github.com/raiseCatError/meowdisplay/commit/418370aaf25db74426942ae99e3684fca2a2adfb))
* **ios:** keep prompts, the keyboard bar and Demo Mode off an iPhone Duo fold ([e42ea93](https://github.com/raiseCatError/meowdisplay/commit/e42ea936ad61dfddeb51478273a08be5d5f3def9))
* **ios:** keep Stage Peek labels legible over bright windows ([18fcb30](https://github.com/raiseCatError/meowdisplay/commit/18fcb305e916e09fa4edc48de708377345d118cd))
* **ios:** keep the controls up while Session Actions is open ([1c311da](https://github.com/raiseCatError/meowdisplay/commit/1c311dabcd9ab401a68e3e3166a2eead2653fdc6))
* **ios:** keep the Settings session menu off a faded rail and Auto-hide paused ([dfd5184](https://github.com/raiseCatError/meowdisplay/commit/dfd518470b2609196d3ad193e075682b168c8fca))
* **ios:** keep the typing location above the keyboard with Zoom While Typing ([da8dd2d](https://github.com/raiseCatError/meowdisplay/commit/da8dd2d9cc8d2a861b860efb309110c9dd3569d5))
* **ios:** keep Window view pane chrome on the picture while typing ([c270811](https://github.com/raiseCatError/meowdisplay/commit/c270811698b5db35fd853e80e635fd574cbefc07))
* **ios:** let a fast two-finger double-tap reset a Window view pane ([00590da](https://github.com/raiseCatError/meowdisplay/commit/00590da6179fe1749ee084749fedd44e1057769f))
* **ios:** map touches through the picture as drawn while it animates ([ff57e44](https://github.com/raiseCatError/meowdisplay/commit/ff57e44461362491569cd799f008b659e762e594))
* **ios:** republish the iPad canvas after rotation in Custom layout ([a0be1af](https://github.com/raiseCatError/meowdisplay/commit/a0be1afd492ae807b8f2fd9ef851fbd1df76dea3))
* **ios:** split the keyboard bar around an iPhone Duo fold ([b3103fb](https://github.com/raiseCatError/meowdisplay/commit/b3103fb0f8a7e6714b82d11b5b956e68454f1115))
* **ios:** stop retrying audio playback during an audio interruption ([cb6b030](https://github.com/raiseCatError/meowdisplay/commit/cb6b0304f9d66bf744abcb9c8bc4d903b368c480))
* **ios:** time arrow-key repeats with CACurrentMediaTime ([2ad3955](https://github.com/raiseCatError/meowdisplay/commit/2ad3955b89c92323e3c932aec8d8fb544f15d9d4))
* **ios:** use the dense Stage Peek surface with Increase Contrast ([51982f3](https://github.com/raiseCatError/meowdisplay/commit/51982f38edacd391386baebc167ccac5d65cdbfa))
* **lock-screen:** cursor, clear cover, opt-in default, Extend, audit F1-F7 ([fea4608](https://github.com/raiseCatError/meowdisplay/commit/fea4608f56e7c27d9d144757ff7c532b216530d8))
* **lock-screen:** no pre-lock picture, snapshot or PiP of the lock screen; keyboard keeps its owner ([f50f773](https://github.com/raiseCatError/meowdisplay/commit/f50f773b08ee524cd717890586967c45d260da9d))
* **lock-screen:** one lock-episode boundary for every input family ([d82739d](https://github.com/raiseCatError/meowdisplay/commit/d82739df3f9e27e5b52441e76ab43a47e4499816))
* **lock-screen:** survive the mode switch's first notice; Mirror; return after a timeout ([89445a2](https://github.com/raiseCatError/meowdisplay/commit/89445a2faefc9d7f0842b64e4eaeaeca1b8b3384))
* **lock-screen:** the control tray drops keyboard mode when unlocking closes the keyboard ([6d05f92](https://github.com/raiseCatError/meowdisplay/commit/6d05f9206d25f881c1923d60581ae898aef3c898))
* **lock-screen:** the password field stays above the keyboard; its hide key closes it ([6391324](https://github.com/raiseCatError/meowdisplay/commit/6391324a601e19f5e55243111455ca1c83843e0f))
* **mac:** capture an offscreen window at the highest active display scale ([c847e78](https://github.com/raiseCatError/meowdisplay/commit/c847e78f6efc88880c79d0775b349479625d2352))
* **mac:** capture Window view panes at the display's real backing scale ([6c769ca](https://github.com/raiseCatError/meowdisplay/commit/6c769caca00403d5e32549599f97fd4ba901aa0e))
* **mac:** clarify physical pairing approval guidance ([5d54c6a](https://github.com/raiseCatError/meowdisplay/commit/5d54c6a522719dde3b74e5db27e1d8d4b079adf0))
* **mac:** don't let an automatic attempt absorb an explicit Connect ([c099858](https://github.com/raiseCatError/meowdisplay/commit/c0998589502b7aa96ac71298548cb8923d03aae4))
* **mac:** explain refused pairing approval ([bc31047](https://github.com/raiseCatError/meowdisplay/commit/bc3104717dcbf6fae5f8161d77f735daf2f25c77))
* **mac:** fall back to 2x for a window on no display ([79ec277](https://github.com/raiseCatError/meowdisplay/commit/79ec2770760d8285b88f9749997cddff8cb27ad5))
* **mac:** keep the capture configuration on live changes ([4abe757](https://github.com/raiseCatError/meowdisplay/commit/4abe757a13183fdee8e0fefac63627fa0ffda46b)), closes [#172](https://github.com/raiseCatError/meowdisplay/issues/172)
* **mac:** only offer USB Connect for a device that is plugged in ([85fb352](https://github.com/raiseCatError/meowdisplay/commit/85fb352945e70afcde0c25bc9d014498e03e6289))
* **mac:** open request panels on the owner's Space and display ([1b2921a](https://github.com/raiseCatError/meowdisplay/commit/1b2921a04d655efc26031a5a1baf92ddba47d69e)), closes [#191](https://github.com/raiseCatError/meowdisplay/issues/191)
* **mac:** resize a Window view pane's capture when its window changes size ([531e7ce](https://github.com/raiseCatError/meowdisplay/commit/531e7ceb4427a6b0bc8d2b291b8ae7f11bef41fb)), closes [#138](https://github.com/raiseCatError/meowdisplay/issues/138)
* **mac:** resolve a Bonjour QUIC service before building the multiplex group ([#219](https://github.com/raiseCatError/meowdisplay/issues/219)) ([add52c4](https://github.com/raiseCatError/meowdisplay/commit/add52c4df27a9b7b59e0df67a931d0f0e0ee81c2))
* **mac:** restart streaming once when a receiver changes a setting ([1336740](https://github.com/raiseCatError/meowdisplay/commit/13367403ec6e2d2b9482f244ed069d86785fd788))
* **mac:** send the last frame the rate limit turned away ([11a555b](https://github.com/raiseCatError/meowdisplay/commit/11a555bd6bdf99c63d3d739bca00fbadb78ba1e3)), closes [#123](https://github.com/raiseCatError/meowdisplay/issues/123)
* **mac:** show and bound a Connect that never reaches the device ([cc55bb5](https://github.com/raiseCatError/meowdisplay/commit/cc55bb596c5172bbd453525e9f8c31eec26438ff))
* **mac:** show owner authentication as its own pairing step ([f9610d5](https://github.com/raiseCatError/meowdisplay/commit/f9610d55f837bb90c9d4032fb08ec77630f17a29))
* **receiver:** don't offer Remove from Layout on the last Window view pane ([eade970](https://github.com/raiseCatError/meowdisplay/commit/eade970c655492ac76dd5c00ac4c7b1a6e9efd47)), closes [#120](https://github.com/raiseCatError/meowdisplay/issues/120)
* **receiver:** end nothing from the receiver while the Mac reads the goodbye ([6de8311](https://github.com/raiseCatError/meowdisplay/commit/6de831167e30b94f223014620a225327ed250ec8))
* **receiver:** keep a QUIC connection open until the Mac reads the goodbye ([53b89f6](https://github.com/raiseCatError/meowdisplay/commit/53b89f61f2ea08e81e8a056f56b7eb8a1f9124d0)), closes [#162](https://github.com/raiseCatError/meowdisplay/issues/162)
* **receiver:** keep the current session when forgetting another Mac ([5beab04](https://github.com/raiseCatError/meowdisplay/commit/5beab04b537a4867d3bbe2f7a67594db4b8cb81f))
* **receiver:** let Cancel win between the Cancel and Remove drop zones ([3dd6d81](https://github.com/raiseCatError/meowdisplay/commit/3dd6d81b91a3e4f4745ed6e7faa8e9ae8d503b9c))
* **receiver:** stop remote input when the surface can't be used ([559a47b](https://github.com/raiseCatError/meowdisplay/commit/559a47b5dd32c788eeaae2d6394b723982a2881b))
* **release:** follow an Android testing candidate without letting it hold the release ([6985194](https://github.com/raiseCatError/meowdisplay/commit/6985194d8549e5da0c0db8265b461416aa94c82d))
* **release:** refuse a release that requires Android on a testing track ([3063a50](https://github.com/raiseCatError/meowdisplay/commit/3063a50f06fa28f4a2f0eb64f78d84c5993df625))
* **release:** store a raw App Store Connect key base64-encoded, as the release code reads it ([8b694e0](https://github.com/raiseCatError/meowdisplay/commit/8b694e0f0606c311bff95a375d85ab88b2681b82))
* **release:** write release-state with the release App's token ([e8511a3](https://github.com/raiseCatError/meowdisplay/commit/e8511a3b3c72d9140605947dbe6445930e73f5f7))
* **security:** show and accept nothing while the Mac is locked ([e1947dc](https://github.com/raiseCatError/meowdisplay/commit/e1947dc24192d072a769562f9ed4f29006d9b4d4))
* **stage-manager:** switch it through one counted owner that leaves the Dock alone ([fed4ec3](https://github.com/raiseCatError/meowdisplay/commit/fed4ec3832e45b408cec08adcb436b2dada94e8f))
* **stage-peek:** drags put the search keyboard away and never stay stuck ([6b67fe8](https://github.com/raiseCatError/meowdisplay/commit/6b67fe8c55055f012cfd2c03e757cab8a9ae0a00))
* **streaming:** stop receiver profile requests restarting streams under Automatic ([9f5a35c](https://github.com/raiseCatError/meowdisplay/commit/9f5a35ccffcec71f896b6783f10b6677b996e35b))
* **window-mode:** a float circled into a card stays docking until it's dropped ([5194a28](https://github.com/raiseCatError/meowdisplay/commit/5194a2801e9b2a8a38c46c1db96df3508f4f8ce0))
* **window-mode:** a float let go flush with a side stays flush ([62af534](https://github.com/raiseCatError/meowdisplay/commit/62af534a0250b9e09c712e9208b0520e43d52a86))
* **window-mode:** a moving float follows the finger past any edge ([d69495a](https://github.com/raiseCatError/meowdisplay/commit/d69495a87e31439fcaab9c8dea62fb0f4dad046f))
* **window-mode:** a peek, a pull and a tap carry on from where the strip is drawn ([0d626d8](https://github.com/raiseCatError/meowdisplay/commit/0d626d847771fe6d4e73329184d504a82bfe4509))
* **window-mode:** a sheet on screen counts before the listing catches up ([cf37c9b](https://github.com/raiseCatError/meowdisplay/commit/cf37c9bc1f71a1936ae0dc88080568c399486d36))
* **window-mode:** a sheet ScreenCaptureKit doesn't list is still its window's ([8c03fe0](https://github.com/raiseCatError/meowdisplay/commit/8c03fe02804b3f18d53a30330c2384bc227de5e9))
* **window-mode:** a small window of the app between a sheet and its window doesn't part them ([39f49fd](https://github.com/raiseCatError/meowdisplay/commit/39f49fd831e2a417742d5962f6c7e0d89a86797b))
* **window-mode:** an app dropped from Stage Peek opens like one picked in the picker ([df6e905](https://github.com/raiseCatError/meowdisplay/commit/df6e905168568e1dead6c4a8a4fef7002a753844))
* **window-mode:** an iPhone shows several floats at once, like an iPad ([958ee6a](https://github.com/raiseCatError/meowdisplay/commit/958ee6afcc20152a8a13843e279281af63f8df7e))
* **window-mode:** an Open panel wider than its window is its sheet when the app confirms it ([e8c605b](https://github.com/raiseCatError/meowdisplay/commit/e8c605b44851782ee336c2176d4e9c9924fd0369))
* **window-mode:** apps running without a window can be asked for one ([56465b1](https://github.com/raiseCatError/meowdisplay/commit/56465b1a3391fc7227c2ddfa0d3333d3fe2b51ec))
* **window-mode:** arranging floats leaves Mac focus alone; leaving Extend asks first ([1826768](https://github.com/raiseCatError/meowdisplay/commit/182676891c835256b15728ba7cede19addea4246))
* **window-mode:** ask for app icons on every connection, not only while browsing ([316a501](https://github.com/raiseCatError/meowdisplay/commit/316a501aa4fc1d582d1f2c4e04fcf6070a3e0896))
* **window-mode:** chooser taps land where the chooser is drawn ([317af87](https://github.com/raiseCatError/meowdisplay/commit/317af8743818786ff6438794438d2544c9e6941f))
* **window-mode:** circling switches only on a deliberate loop, and again the other way ([b017c30](https://github.com/raiseCatError/meowdisplay/commit/b017c30e4d45cdd89bdd568bbe840d501368f22d))
* **window-mode:** Demo Mode strips keep clear of its controls and safe area ([9d98bf3](https://github.com/raiseCatError/meowdisplay/commit/9d98bf30f8d14a8f691739671aa22ee6a2ca97a1))
* **window-mode:** divider holds leave tucked strips their touches ([191ad4e](https://github.com/raiseCatError/meowdisplay/commit/191ad4e7ceeeb20636c300c796df52d723c2647c))
* **window-mode:** draw tucked floats' strips again ([5b64e18](https://github.com/raiseCatError/meowdisplay/commit/5b64e189bb6515feb154663bc555c6c818415bb5))
* **window-mode:** every tucked float keeps a strip a finger can reach ([2484608](https://github.com/raiseCatError/meowdisplay/commit/248460856e90ca39a1f6e0f531501d98dc103f90))
* **window-mode:** float chrome no longer shows through floats; stable options menu ([3826b15](https://github.com/raiseCatError/meowdisplay/commit/3826b1569bddbb654c1851e9ce9ec176944c125d))
* **window-mode:** float over the mirrored desktop, never from Extend; Minimize on Mac sticks ([82f834a](https://github.com/raiseCatError/meowdisplay/commit/82f834a23319b5a7013421a2844d9a1a08c82d8c))
* **window-mode:** float selection stays local; typing-paused notice on floats ([e78c35a](https://github.com/raiseCatError/meowdisplay/commit/e78c35a56012010ab2013be7370f8c128caf31d1))
* **window-mode:** give each pane title its own accessibility frame ([3a350b1](https://github.com/raiseCatError/meowdisplay/commit/3a350b1f54538460d8c688e1541bbc0002f90eba))
* **window-mode:** keep each pane's title layer from becoming one pane-sized element ([ffedde1](https://github.com/raiseCatError/meowdisplay/commit/ffedde1861da6eca42c1c596e2d3f11d212362e4))
* **window-mode:** keep the drag HUD, Arrange's bar and float chrome clear of unsafe edges and controls ([afb8b4a](https://github.com/raiseCatError/meowdisplay/commit/afb8b4af06e8c50930e84ead33c0e8535bcc2145))
* **window-mode:** keep the original frame when Fill is chosen again ([530aba0](https://github.com/raiseCatError/meowdisplay/commit/530aba0e931b40988ea7b6704ed74fefb4e98ebb))
* **window-mode:** let Window view input through the macOS 27 Dock's display-wide window ([6002330](https://github.com/raiseCatError/meowdisplay/commit/6002330bd2a097481078a1deb0b2ebb01b413e8d))
* **window-mode:** Mac re-checks control right before opening an app ([dd9bd2a](https://github.com/raiseCatError/meowdisplay/commit/dd9bd2aed4e735e4339e5e02ad53d1a09760b5df))
* **window-mode:** Mission Control notice on each paused pane and float, not one banner ([857302d](https://github.com/raiseCatError/meowdisplay/commit/857302d92122f5861af3dcdc3d1c6a2708bc79be))
* **window-mode:** no prompt to float from Mirror; Show on Mac on a minimized float ([e42259f](https://github.com/raiseCatError/meowdisplay/commit/e42259f47555959f59aee0069d6e14afeefd1848))
* **window-mode:** one app icon placeholder for titles, Stage Peek and its dock ([4ab9761](https://github.com/raiseCatError/meowdisplay/commit/4ab9761fe4e5fc32e53d00e49310b4e4f5899917))
* **window-mode:** one app icon placeholder on the docking card and tucked strips ([c405704](https://github.com/raiseCatError/meowdisplay/commit/c4057043eaecb7a907828ba924e89f0e77af3e96))
* **window-mode:** one hold on a folded pane title opens its options ([300a12c](https://github.com/raiseCatError/meowdisplay/commit/300a12c67f6fabf237a63990e2831983cde50db3))
* **window-mode:** picker opening times waits with the wall clock, not systemUptime ([d13cbfe](https://github.com/raiseCatError/meowdisplay/commit/d13cbfecfad610fc0b339cde4c3e6183fb3eeb81))
* **window-mode:** place Window view overlays clear of unsafe edges and controls ([fcd49ff](https://github.com/raiseCatError/meowdisplay/commit/fcd49ffe5ce68d38b58833cab03e56f99f95f6c6))
* **window-mode:** presses reach Open and Save panels shown in a pane ([97f6178](https://github.com/raiseCatError/meowdisplay/commit/97f617844e783a99943bebf6c3b75a5db88f5d51))
* **window-mode:** read the window list fail-closed and test the hit-test's coordinates ([06bc317](https://github.com/raiseCatError/meowdisplay/commit/06bc317720d63a84b96fde0ab57439bf61e53039))
* **window-mode:** say which windows Mission Control pauses, and let their notice fold ([55e23c8](https://github.com/raiseCatError/meowdisplay/commit/55e23c85417f4556534977ca719ec3841882620d))
* **window-mode:** sheets found live shape the pane and take typing ([41b9726](https://github.com/raiseCatError/meowdisplay/commit/41b972656fc44431939eae4f12bae28ac5c4583a))
* **window-mode:** show one Mission Control banner above panes and floats ([c83a765](https://github.com/raiseCatError/meowdisplay/commit/c83a765134beb10e101c84496b0f1005a6683ea3))
* **window-mode:** the Mac locking ends drags, float moves and app openings ([9117ae2](https://github.com/raiseCatError/meowdisplay/commit/9117ae2ab2be3c752bc1c8632c69358c81861668))
* **window-mode:** the open-app question points at its app on iPad ([35a9e0a](https://github.com/raiseCatError/meowdisplay/commit/35a9e0af7e730789ac65470361dddc18e9235012))
* **window-mode:** the picker's open-app question offers Request Control without control ([dc6b1a0](https://github.com/raiseCatError/meowdisplay/commit/dc6b1a05e0be8b1364fb82e135921ef7d37e0c3e))
* **window-mode:** window picker finds apps that aren't open and opens them into its tile ([bd13168](https://github.com/raiseCatError/meowdisplay/commit/bd13168531231067fa85a63f17e46222ef817535))
* **window-mode:** ws 2 only from receivers that draw floats; Float zone and placement ([8b94c82](https://github.com/raiseCatError/meowdisplay/commit/8b94c82c1890d018f50c6b3031d19df591a5936a))


### Performance Improvements

* **cursor:** draw the Mac cursor on the receiver's refresh and report every step ([13afc9f](https://github.com/raiseCatError/meowdisplay/commit/13afc9ff07e7bc235b59866e91cc7230828bd2eb))
* **ios:** draw the Mac cursor on the display refresh ([2acf254](https://github.com/raiseCatError/meowdisplay/commit/2acf25455c194205897585dbc605fc3c60c68727))
* **mac:** report every cursor step the wire carries ([cee5356](https://github.com/raiseCatError/meowdisplay/commit/cee53562c2bf8d973aac4c3bc84324bc7328b015))

## [2.0.0](https://github.com/raiseCatError/meowdisplay/compare/v1.20.0...v2.0.0) (2026-10-31)


### Features

* **receiver:** a Remote Access knock reports how it ended (Tailscale Phase 0) ([d3e61e8](https://github.com/raiseCatError/meowdisplay/commit/d3e61e82b06c1e298c8f241fb20c58c1584e31f6))
* **devices:** a short ID per Mac from its identity key (own HKDF label, not the fingerprint) tells same-named Macs apart: iOS home and Paired Macs, Android home, and This Mac's ID in the Mac's Settings ([d25e4f3](https://github.com/raiseCatError/meowdisplay/commit/d25e4f30a5e3f32cc64ba8187651d58040a58a0a))
* **remote:** a switch for automatic Remote Access in every app ([26ef126](https://github.com/raiseCatError/meowdisplay/commit/26ef126870273302564cb5d003ca5453be4ebc2c))
* **android:** A/V Sync both ways, including picture later than sound ([37f43bd](https://github.com/raiseCatError/meowdisplay/commit/37f43bd68f242d6594835ee3251adeae4b5df5a4))
* **mac:** accept a whole keyboard, key repeat and fine scrolling from receivers ([f514980](https://github.com/raiseCatError/meowdisplay/commit/f514980f440cda9db043608eb068e4d522e48862))
* **android:** accessibility pass — TalkBack labels, roles, states and headings across Home, pairing, Settings, Window-mode panes and menus, Stage Peek, Remote Files and the editors; live status announcements; 48dp targets; the live Mac view is named; text wraps at large font sizes ([45db122](https://github.com/raiseCatError/meowdisplay/commit/45db122c70b0634d3a4acdc1d12f60e2d43041e6))
* **ios:** accessibility pass: Mac screen as a direct-touch element, connection and control announcements, Voice Control names for tray keys and Connect, VoiceOver-adjustable pane divider, no auto-dismiss under VoiceOver, Reduce Motion fades, headings and hidden decorative icons ([990375b](https://github.com/raiseCatError/meowdisplay/commit/990375b7937572295db7eb9c79f5aafe305c8802))
* **mac:** add a per-device Mirror/Extend assignment model ([4e8e4e8](https://github.com/raiseCatError/meowdisplay/commit/4e8e4e88ed23c33afb4ca6d3fc8ad41ff44f6c37))
* **ios:** add a Return key to the touch controls ([af961c5](https://github.com/raiseCatError/meowdisplay/commit/af961c59b6d3a75a59f4a132c0762cedf77d5988))
* **window-mode:** Add to Current Stage for a window in Stage Manager's strip (iPhone, iPad, Android) ([103ed8b](https://github.com/raiseCatError/meowdisplay/commit/103ed8ba1bb0ce696b6fbd8f7e4f813956fa162d))
* **ios:** allow local viewport zoom to 8× and keep rotated pans on screen ([1cc4930](https://github.com/raiseCatError/meowdisplay/commit/1cc4930c64a182fdf36f27deedc81caeceb695f0))
* **ios:** announce the window's size as the Extend panel ([8eadbad](https://github.com/raiseCatError/meowdisplay/commit/8eadbad27b1ca609dd7121168e3fedcd3df3332b))
* **android:** another Mac waits until its invitation is accepted (F2) ([4b15e93](https://github.com/raiseCatError/meowdisplay/commit/4b15e93f0edab191485ab5446d1407c25d6c9a56))
* **receivers:** another Mac waits until its invitation is accepted (F2) ([8838641](https://github.com/raiseCatError/meowdisplay/commit/8838641aad86f7dad1ec5a5e4f784cd8a269314f))
* **stage-peek:** apps bar opens to four rows, then the whole screen; search filters the apps bar on iPhone, iPad and Android; choosing an app in the grown bar closes it ([70d3507](https://github.com/raiseCatError/meowdisplay/commit/70d3507b5db2c272cf8479478badc31ede7f39fe))
* **android:** arbitrate receiver-surface touches like the iOS receiver ([737ff12](https://github.com/raiseCatError/meowdisplay/commit/737ff12fa76d2b8b38e66c9b472c3033154fc557))
* **android:** authenticated media session core ([4086eff](https://github.com/raiseCatError/meowdisplay/commit/4086eff9299f177cf620de45caf93a599e6eedf0))
* **window-mode:** automatic fill (no letterbox in split panes when it hides little), zoom and pan keep the pane's shape, tabbed panes, window drop zones (labels = tab, edges = split, middle = replace); shared vectors schema 2 ([de34388](https://github.com/raiseCatError/meowdisplay/commit/de3438889c77cb52b6d3fbcd9ab4a36fe13cad0d))
* **android-core:** automatic fill, pane-shaped zoom, tabbed panes, window drop zones, 9 panes on phones, layout record schema 2; Dock-style compact Stage Peek, tap/flick entry and natural scrolling (same vectors as Swift) ([25f7e64](https://github.com/raiseCatError/meowdisplay/commit/25f7e648092b9afc7282bbb8d4346ed1ba871e5b))
* **android:** bridge software and hardware typing to the Mac like iOS ([1abd2d4](https://github.com/raiseCatError/meowdisplay/commit/1abd2d43d9de9d3ff6dda2e4626b3dda6f316777))
* **input:** Classic Direct Touch by default; phones start in Trackpad, iPads and tablets in Direct Touch (schema 21, applied once to existing installs) ([e9bbfb0](https://github.com/raiseCatError/meowdisplay/commit/e9bbfb05a13791a8df723fae5c5022f87bf62f53))
* **devices:** Clean Up old entries in the Mac's Known Devices and iOS Paired Macs ([0fc5b2d](https://github.com/raiseCatError/meowdisplay/commit/0fc5b2d210ca9e74d695f169401ce2bc4efec0b6))
* **android:** Clean Up old Mac entries; pins record when they were paired, and no platform guesses among undated pairings ([8cbab2f](https://github.com/raiseCatError/meowdisplay/commit/8cbab2f2dcaaa50a013d86c541879a915136eaf1))
* **android:** Connection Requests per Mac and Automatically Allow, Forget confirmation, Zoom While Typing, Device Name, Mirror-isn't-available notice while extending ([d1fbc73](https://github.com/raiseCatError/meowdisplay/commit/d1fbc734c87701e264b86229dc48b58c6d585018))
* **android:** Control key can type Command on hardware keyboards ([7bd6a45](https://github.com/raiseCatError/meowdisplay/commit/7bd6a452f09dd251fcc847b0c8dda25e4bf407c9))
* **android:** CoreGraphics geometry for the ported receiver controls ([0894cfb](https://github.com/raiseCatError/meowdisplay/commit/0894cfbbf343a82f5dfe5acb645a10e72737d09e))
* **android:** Custom Layout editor, full Function Tray editor, chord palette and gesture command editors; F1–F12 in the shared key list ([35d3022](https://github.com/raiseCatError/meowdisplay/commit/35d302280ad7ed1da0f917b84a3199a2f67fa044))
* **android:** decode H.264 and HEVC to the receiver surface ([3eee1fa](https://github.com/raiseCatError/meowdisplay/commit/3eee1fa3bcf0f9103416359c424e7ce89aeda2c9))
* **remote:** dial reported Tailscale addresses on verified paths ([4914723](https://github.com/raiseCatError/meowdisplay/commit/491472305bfc4151626f0f140ef2e375012aad3d))
* **stage-peek:** Dock-style compact peek, natural scrolling, search and app strip, tap/flick entry, bar in Mirror/Extend ([f02582b](https://github.com/raiseCatError/meowdisplay/commit/f02582b205542f6d00d132a0dea164b7f5157b06))
* **window-mode:** drag an app from Stage Peek onto a pane: one window goes in, several ask which, none offers to open it (control) and places its first new window there ([b5bf4ba](https://github.com/raiseCatError/meowdisplay/commit/b5bf4ba3f27803cb34428dc3f11ccd47ad5728f3))
* **window-mode:** each pane is an accessibility element (its action selects the pane, never a tap through to the Mac); live UI test for the two-finger turn and the Trackpad cursor ([da6b6ed](https://github.com/raiseCatError/meowdisplay/commit/da6b6ed499ae7ec3cd6b1ff146f6cbba6960f556))
* **window-mode:** each tab keeps its own rotation, Fit/Fill and zoom (saved with the layout); drag a tab along its own labels to reorder ([ca189eb](https://github.com/raiseCatError/meowdisplay/commit/ca189eb116c6ae296b6191cc5f5dc279f00831ea))
* **remote:** filter reported Tailscale endpoints in both apps ([2357d42](https://github.com/raiseCatError/meowdisplay/commit/2357d42541a0602f4ab2ae51568d6ead74e32dbe))
* **stage-peek:** floating window switcher for Window mode on iPhone/iPad ([d727146](https://github.com/raiseCatError/meowdisplay/commit/d72714688487d24db0dea6a1914be091eb46bf6a))
* **window-mode:** free-canvas panning in every pane — any edge or corner of the source can be brought to the pane's centre and stays there at 0.7x-8x (empty canvas intended, the source always covers the centre so it can't be lost); same rule on the Mac, iOS and Android (shared vectors); tests for edges, corners, diagonal pan, reverse, reset, rotation, resize and empty-canvas input ([a88a3b5](https://github.com/raiseCatError/meowdisplay/commit/a88a3b567b2a313c285cd4bb5369eb2d7e3bb74e))
* **stage-peek:** Full Desktop card at the top of the stack; full-desktop view offers "Switch to Window view?" (yes/no, once per launch) ([e649f32](https://github.com/raiseCatError/meowdisplay/commit/e649f32d0c5cecf752f5dfcf22c82e2b07803104))
* **window-mode:** Full Desktop is a pane source (Mac captures a whole display into a tile, input lands on that display); drag from the compact peek, a Cancel drop zone, drop a window onto the desktop in Mirror/Extend to start Window mode beside it; empty panes always close up and 2x2/3x3 fill from open windows ([75e5266](https://github.com/raiseCatError/meowdisplay/commit/75e5266308955cd5fd799ab227f5819fbfcd21d9))
* **mac:** give each connected device its own Mirror/Extend mode ([cdb2f2d](https://github.com/raiseCatError/meowdisplay/commit/cdb2f2d4a286058387972cde6718da7babd9d6f8))
* **android:** Help & About, and How to Connect on Home ([3b826f8](https://github.com/raiseCatError/meowdisplay/commit/3b826f873302156c3932f3ba021481512cfce231))
* **android:** home matches the iPhone: centred logo, name and status on top, Settings & Help at the bottom centre ([307dfb1](https://github.com/raiseCatError/meowdisplay/commit/307dfb10b4b8050b88bd700fe184e79a524c826d))
* **android:** inline Request Control wherever an action needs control (Close Window in Stage Peek and the gallery, opening apps, pane Minimize/Close, Remote Finder apps) — the same request as Settings, Awaiting Approval in place, Ask Again; never repeats the action ([e53759f](https://github.com/raiseCatError/meowdisplay/commit/e53759f17b3f6e8bcdf5b662bdba961819ed8d9d))
* **iOS:** inline Request Control wherever an action needs control (Close Window in Stage Peek and the gallery, opening apps, Remote Finder Open on Mac and apps) — the same request as Settings, Awaiting Approval in place, Ask Again after a no; never repeats the action by itself ([68cc73e](https://github.com/raiseCatError/meowdisplay/commit/68cc73ee13619faecb56cc398804e3a56f61bb60))
* **window-mode:** iOS panes — tab labels (shortened, scroll by finger), hold a label to move/merge/split panes, floating label menu (Fullscreen on This Device, Minimize/Close on Mac), drag windows from Stage Peek onto panes, local fullscreen with fading strip, Closed on Mac + Open on Mac; 2x2 and 3x3 on phones (9 panes, minimum size decides) ([4160dc3](https://github.com/raiseCatError/meowdisplay/commit/4160dc3a130c735258b269071825e28ad376d361))
* **stage-peek:** iOS — opens over Mirror/Extend/Window without changing the mode; floating glass search and Dock carousel of every Mac app (Finder first); expanded two-column gallery with displays and real stills; app empty state with Open on Mac; Launchpad with favorites and recents; edge-bar hint and touch haptic ([bdb9146](https://github.com/raiseCatError/meowdisplay/commit/bdb9146308e26682f6003819f42a3eda1308133e))
* **clipboard:** iPhone/iPad Unified Clipboard — Settings ▸ Clipboard (off by default; direction, types, files, size, automatic sending with the iOS paste prompt explained), copies from the Mac written for this device only, Send to Mac with the system Paste button, Mac-copied files saved or shared on request, same-moment copy to choose; Demo shows it off ([377e1ed](https://github.com/raiseCatError/meowdisplay/commit/377e1ed5dd0bf92534276bc2cfb37496fe7f5f39))
* **receiver:** keep recovering over Remote after the quick attempts (F8) ([4fbf85a](https://github.com/raiseCatError/meowdisplay/commit/4fbf85a8067a24641f1808d455ec4c97e03ed032))
* **workspace:** layout engine and tile transform for window workspaces ([254e323](https://github.com/raiseCatError/meowdisplay/commit/254e32333f8d9f759ff31cf1b5aea4b6cfbd5d5b))
* **mac-receiver:** let this Mac's keyboard and trackpad control the sending Mac ([e66337c](https://github.com/raiseCatError/meowdisplay/commit/e66337c11846771e03f13e6bfa7de96784648ec2))
* **window-mode:** Mac browses windows, displays and apps in every display mode; queued, cached stills; full app catalog; launch without activation; minimize on Mac ([e0b4518](https://github.com/raiseCatError/meowdisplay/commit/e0b45182770765235931d9bcb6053102719f63c0))
* **clipboard:** Mac Unified Clipboard — off by default; per-device Ask/Always/Block and direction (by install id) with the owner's prompt; pasteboard watcher that reads only for a ready device, skips private items and never re-sends its own writes; current-host-only writes; relay between devices; verified ranged transfers; Settings ▸ Clipboard and Devices ▸ Clipboard ([6640853](https://github.com/raiseCatError/meowdisplay/commit/6640853358345900a2d822ae834894d0610060a9))
* **android:** MeowDisplay control overlay in Compose ([5197020](https://github.com/raiseCatError/meowdisplay/commit/51970201fe6b9e113e5236e84d710818c4d16c01))
* **android:** MeowDisplay's own icon, logo and blue theme ([9b562b4](https://github.com/raiseCatError/meowdisplay/commit/9b562b4d273ced538caa6eec00ec04afd3e7938a))
* **ios:** minimal home: icon, name and one status line, one Macs card, quiet links, Settings & Help ([42f90cc](https://github.com/raiseCatError/meowdisplay/commit/42f90cce95c9392b29db12ee20b4e66d1bf55323))
* **android:** minimal home: one Macs card, short status, How to Connect and This Device as links ([89030f3](https://github.com/raiseCatError/meowdisplay/commit/89030f3f42f335b2585b0e8e00751ca6901bfe6c))
* **window-mode:** Mission Control pauses panes without restarts; devices say 'Mission Control is open on your Mac. Video is paused.' and one pane offers Exit Mission Control (control only; the Mac re-checks it is open before pressing Escape) ([0941f86](https://github.com/raiseCatError/meowdisplay/commit/0941f86997ef1f301339595bcd829f0a300585ad))
* **touch:** Natural Touch engine style (tap, swipe scroll, press-drag, long-press right click) with Classic unchanged; touchStyle preference, schema 19, shared gesture vectors ([52e522c](https://github.com/raiseCatError/meowdisplay/commit/52e522c4ccf5fbbe5a11471be576acf73cb55b39))
* **android:** Natural Touch style, Touch Style setting and one-time hint; shared gesture vectors ([6f146ca](https://github.com/raiseCatError/meowdisplay/commit/6f146ca7fc011f22570917382f92d9afaf3446ff))
* **privacy-shield:** OLED care — the cover's message and Unlock button move every minute, dim after a minute with no one at the Mac and go dark after five; local input brings them back ([ad9be49](https://github.com/raiseCatError/meowdisplay/commit/ad9be4947395bee0cf53d91fb0cbd9407d474e23))
* **window-mode:** one window per tile, tap a tile to type there, quiet restore of minimized windows, dark letterbox ([22bbb17](https://github.com/raiseCatError/meowdisplay/commit/22bbb17e5367baf0091dad7dba954efc5adf65a6))
* **window-mode:** opt-in Bring Stage Manager Windows Forward (Settings ▸ Controls, off by default) — choosing a window in Stage Manager's side strip also brings it forward on the Mac so it streams live; needs control (the Mac enforces it); iOS and Android ([93300d8](https://github.com/raiseCatError/meowdisplay/commit/93300d847af8b6a2cdd1e23abbacccaba5f585bc))
* **devices:** paired devices show who uses each Mac (its user's full name, from the welcome inside the authenticated session only, never discovery), next to the Mac's name and short ID on iOS home and Paired Macs and Android home; Mac setting Show My Name to Paired Devices (on; off makes devices drop it at their next connection); forgotten Macs lose it ([73580dc](https://github.com/raiseCatError/meowdisplay/commit/73580dce017e1f1f0bde34e7cb042e58758e271b))
* **window-mode:** pane menu bar on Android (same bar, drop-downs, submenus, Show/Hide in the label menu); the demo Mac has menus for its sample apps; the app's own menu is the bold first title (iOS + Android); pane labels keep clear of the demo badge ([a1d8ea9](https://github.com/raiseCatError/meowdisplay/commit/a1d8ea9e82bf81c8aee4123bb5b8eaf9ff2ccebc))
* **window-mode:** pane menu bar — the focused pane's app menus (File, Edit, …) as a bar under its label, read from the Mac through Accessibility one level at a time; tap a title for its drop-down (submenus, shortcuts, check marks); an item is pressed on the Mac only with control, after its window comes forward and only if every title on the way still matches; never the Apple menu; Show/Hide Menu Bar in the label menu; PROTOCOL.md 6.13 (iOS + Mac) ([bed6359](https://github.com/raiseCatError/meowdisplay/commit/bed6359c8bc63decac87feb8dc99ca331654b7bb))
* **window-mode:** pane outlines follow the screen's rounded corners at the outer screen corners only (iOS estimated from the device shape, Android from the window's rounded-corner insets); inner corners stay square ([0e4649c](https://github.com/raiseCatError/meowdisplay/commit/0e4649c0d243018aa9ded1e63c707e5e85e26b2b))
* **mac:** pause and Video Off stop window streams; setting to turn Window mode off ([4006df5](https://github.com/raiseCatError/meowdisplay/commit/4006df5aa8402b541dcaafb7341a60706c276e65))
* **android:** per-Mac Request Input Automatically ([02b1707](https://github.com/raiseCatError/meowdisplay/commit/02b1707cb80b0976366f7e556212d153bb894031))
* **window-mode:** per-tile zoom on iPhone — pinch and pan one tile, captured sharp on the Mac ([fd3a026](https://github.com/raiseCatError/meowdisplay/commit/fd3a026f1a42f6a7bbfdd6a6ff77b0ea7d863347))
* **android:** performance overlay ([a1d7a64](https://github.com/raiseCatError/meowdisplay/commit/a1d7a64550bcb72b0d61d9fd5798ac53b654ea4c))
* **android:** Picture in Picture ([0ae4cd8](https://github.com/raiseCatError/meowdisplay/commit/0ae4cd89779a3dcf981a918fa490ec313c0e9f42))
* **window-mode:** pinch shows at once as a local zoom of the pane (scaled still, clipped to the pane) until the Mac's sharp frame lands; two-finger double-tap resets the pane under the fingers and never right-clicks the Mac (a two-finger tap's right-click waits 0.25 s in Window mode); iOS and Android, shared preview math with tests ([b776c62](https://github.com/raiseCatError/meowdisplay/commit/b776c625cf679e4422de49e29adc3b981061114c))
* **android:** port remote viewport logic from the iOS receiver ([b8397c9](https://github.com/raiseCatError/meowdisplay/commit/b8397c9f5d14d2a9848af5055546fbc9d53741a1))
* **android:** port the pad and custom control layouts from the iOS receiver ([c3bf40c](https://github.com/raiseCatError/meowdisplay/commit/c3bf40ccca163c7fc4ddcce75a8a847a1b3c4061))
* **android:** port the pointer gesture engine, scroll momentum and keyboard edit planner from the iOS receiver ([1d1868a](https://github.com/raiseCatError/meowdisplay/commit/1d1868add287551e02dbb33feea0f6692ad2d30a))
* **android:** port the receiver control model from the iOS receiver ([eb317af](https://github.com/raiseCatError/meowdisplay/commit/eb317aff688d7a375ffe857f25cfc2a201be69ad))
* **android:** port the secure receiver protocol to Kotlin ([4a81053](https://github.com/raiseCatError/meowdisplay/commit/4a81053825c25c74598ecf594c69c1ce7339e198))
* **android:** port tray geometry and the receiver controls tests from the iOS receiver ([4db4b8d](https://github.com/raiseCatError/meowdisplay/commit/4db4b8d9e76fe1b5c86389d13c948fc661c05df2))
* Privacy Shield — while a device is connected the Mac covers its own screens in black (on by default for remote connections, off for local Wi-Fi/peer-to-peer/USB/hotspot; each set in Settings ▸ System and kept); the cover is left out of MeowDisplay's captures so the device's picture and control are unchanged; every physical display, not MeowDisplay's virtual ones; reveal needs a click from the Mac's own input and an administrator's password (macOS asks), and it covers again after 5 min (configurable) without physical input; turning it off asks for confirmation (and the password while covering); each connection shows whether it's on, on the Mac and on iOS/Android (welcome privacyShield) ([d060f8c](https://github.com/raiseCatError/meowdisplay/commit/d060f8cbd45e191186f7bef9eb907246a8b4b784))
* **android:** receiver app with Keystore identity and secure pairing ([7dc5116](https://github.com/raiseCatError/meowdisplay/commit/7dc5116a2720f1288155848028d322165a7f5ce7))
* **android:** receiver input view, keyboard, control store and overlay contract ([009def1](https://github.com/raiseCatError/meowdisplay/commit/009def192ac749c8b046b39625605de9c9e84104))
* **window-mode:** receiver model for browsing in every mode — app catalog, displays, prioritized stills with backoff, fuzzy search (shared vectors); browsing gated like the picture on the Mac ([976393b](https://github.com/raiseCatError/meowdisplay/commit/976393b74aa99864fe301ec1debfddb2632129f2))
* **window-mode:** redo, saved layouts per Mac (windows matched again by app when applied), press-and-hold a divider to resize outside Arrange; Layouts menu with arrangements in the Arrange bar (iOS + Android); fix the macOS 12 receiver build (ViewThatFits/scrollDisabled guarded) ([4970d4d](https://github.com/raiseCatError/meowdisplay/commit/4970d4d9e087b3fd150a16b8532415df24983f43))
* **android:** Remote Access core - endpoint parsing, pinned-TLS knock, saved addresses, status, recovery, route labels, Pair over Remote runner ([60bb1e4](https://github.com/raiseCatError/meowdisplay/commit/60bb1e47bba258add061e6195ca6ea225374be20))
* **android:** Remote Access in the app - Add Remote Mac, knock on Connect, status rows, Pair over Remote, route label ([015141b](https://github.com/raiseCatError/meowdisplay/commit/015141b8585b7aeecfd4d5256ab7f7e1bb5b2b90))
* **files:** Remote Finder on Android — the same Finder-like browser (asks the Mac first; locations, breadcrumbs, back button and system Back, list and icon views with stills, search across folders, Quick Look for images and text with pinch zoom, Open on Mac or in a pane's app with control, Show in Folder, Finder Windows, the Mac's apps) and Stage Peek search; the demo Mac answers with a small made-up folder tree; the demo badge no longer covers Stage Peek's search or the Finder header; Applications falls back to the running apps on both platforms ([bd1e684](https://github.com/raiseCatError/meowdisplay/commit/bd1e6841290f809440ae9feac861d19ac0c79c0f))
* **files:** Remote Finder on iPhone — Finder in the Stage Peek carousel opens a Finder-like browser of the Mac's approved folders (asks the Mac first; locations, breadcrumbs, back, list and icon views with Quick Look stills, search across folders, Quick Look for images and text, Open on Mac or in a pane's app with control, Show in Folder, the Mac's apps); Stage Peek search offers the same file search; shared receiver model with tests ([11379d3](https://github.com/raiseCatError/meowdisplay/commit/11379d32fb1ff710bf0bd700fae4868a284913e7))
* **files:** Remote Finder on the Mac — read-only browsing of owner-approved folders (off by default, chosen in Settings, home folder or external drives only, never ~/Library or hidden files, symlinks can't leave the folder); the owner allows each session from a non-activating prompt; list, search, previews, grid thumbnails, open on the Mac (needs control, never activates, optionally in a tile's app); PROTOCOL.md 6.12 ([792d436](https://github.com/raiseCatError/meowdisplay/commit/792d436d4715392e01d6bf38f3f9a9425966e5d2))
* **files:** Remote Finder permissions per device and two-way transfers on the Mac — Ask/Always/Block with approved-folders or all-accessible scope and separate browse, download, upload, modify and delete capabilities (keyed by the authenticated device id, never widened while a device controls the Mac, removed on Forget, re-checked on every request, Revoke ends transfers); the prompt offers This Session, Always Approved Folders and All Files (confirmed); range downloads in parts with digests that fail if the file changes; uploads into a hidden temp file finished atomically with conflict handling and space checks; new folder, rename, copy, move, duplicate, Trash with Put Back, zip/unzip (bsdtar), info, Open With; Settings ▸ Devices ▸ Files ([5d21f7a](https://github.com/raiseCatError/meowdisplay/commit/5d21f7afffdbd7b905607539d55cee88e65019fc))
* **remote:** remoteEndpoints wire format and a store for reported addresses ([66ca0cb](https://github.com/raiseCatError/meowdisplay/commit/66ca0cb4e3a9172d603699a12b8a8e4cbd0be989))
* **privacy-shield:** removed with this Mac's login password (macOS asks; was administrator) after a click from the Mac's own mouse or trackpad; while macOS asks, all remote input is dropped so the password can only come from the Mac's own keyboard, and the prompt is left out of what devices see; devices never see the cover: its windows and the Mac-side notice are made and left out of every capture before they appear (the cover waits for the captures; covers anyway after 3 s and logs it) ([9965776](https://github.com/raiseCatError/meowdisplay/commit/996577612745e48cdc1d8c4ac196aa8c97c79f6e))
* Request Control in place on Stage Manager strip and closed-window tiles (then Show on Mac / Open on Mac), and in Remote Finder's header while browsing without control — iOS and Android ([ccddbdf](https://github.com/raiseCatError/meowdisplay/commit/ccddbdf98f808199b8fd2f3b476e87248bdd6d05))
* **android:** run the secure media listener in the receiver app ([a64868d](https://github.com/raiseCatError/meowdisplay/commit/a64868d1b30732dc7bb774dcaeed923f92ac8665))
* **android:** schedule Mac audio like the iOS receiver ([e4f574d](https://github.com/raiseCatError/meowdisplay/commit/e4f574d120c75b12526efe64cf8271acd450e63b))
* **stage-peek:** scroll the expanded gallery over its cards, Close Window by swipe or X with the Mac's result, Compact Dock band, adaptive gallery columns ([6bf7966](https://github.com/raiseCatError/meowdisplay/commit/6bf7966cb488bb74c0e0ea56183c453a8f9f9e88))
* **remote:** send and keep remoteEndpoints in every app ([4e3aedf](https://github.com/raiseCatError/meowdisplay/commit/4e3aedfdc430e05dccee319b1f7e047f893ea407))
* **mac:** send Android receivers to their own update link ([a04c229](https://github.com/raiseCatError/meowdisplay/commit/a04c22937d96a43de6ac76efb429a3aeda4c69bb))
* **android:** send remote input only under the Mac's grant, never stuck ([60a6a88](https://github.com/raiseCatError/meowdisplay/commit/60a6a88a0d79cb20f0717b2704fcacd6da9b8b12))
* **android:** Session settings show status and an Auto-Reconnect switch ([ae5530b](https://github.com/raiseCatError/meowdisplay/commit/ae5530ba945873f2c143060b135f7d3967419f8c))
* **stage-manager:** Set Up Automatically in Settings > System > Stage Manager ([673445b](https://github.com/raiseCatError/meowdisplay/commit/673445b5490b8284d8ae79b469f1192fadc17bdf))
* **mac:** settings for "Use This Mac as a Display" and safer role switching ([334880f](https://github.com/raiseCatError/meowdisplay/commit/334880fdf98fbcd16fa0b4810de993016701a836))
* **android:** Settings from the home screen, connected or not ([d867376](https://github.com/raiseCatError/meowdisplay/commit/d8673762c7c7dc882724e5fc14c7c17b056ee819))
* **mac:** show and change each device's display mode in its settings ([b48fc01](https://github.com/raiseCatError/meowdisplay/commit/b48fc0198c34c8c8522e4da089368f42a307a5c2))
* **android:** show the MeowDisplay control overlay on the live screen ([a57cf87](https://github.com/raiseCatError/meowdisplay/commit/a57cf87f68b9a0ab708f19cd5b0202e34f5a5ce9))
* **window-mode:** sound follows the panes — the receiver hears only the apps whose windows its panes show (per app: ScreenCaptureKit can't split one app's windows), nothing when no pane shows a window, everything when a pane shows a whole desktop; if macOS can't narrow it, normal sound rather than silence ([a414bdf](https://github.com/raiseCatError/meowdisplay/commit/a414bdf297a7747788c17d1e412683bf17785a5d))
* **stage-peek:** Spatial Overview packing (shared rule) — windows keep their shape, bigger Mac windows look bigger within a clamp, rows without overlap in a stable order, every window at least 72 pt (more pages when needed, one size on every page); Swift + Kotlin + fixtures/stage-peek/spatial.json; tests for 1–50 windows on phone/landscape/tablet/small screens and extreme shapes ([5f8bf47](https://github.com/raiseCatError/meowdisplay/commit/5f8bf47d07f8da3eb45cebda29e7c1c04fed6a3a))
* **stage-peek:** Spatial Overview — Settings ▸ Controls ▸ Expanded Layout: Gallery (default) or Spatial Overview; the expanded peek then shows windows at their shapes and relative sizes (shared packing), with pages when they can't all be comfortably tappable; same tap, hold-to-drag into a pane, menu and close as the gallery's cards; search results stay a grid; iOS and Android ([d379a5a](https://github.com/raiseCatError/meowdisplay/commit/d379a5a62efc4ac6cb77d0ce10ffd85909845425))
* **window-mode:** Stage Manager on the Mac in Settings — the Mac always reports on/off; Turn Off (confirmed, restored when Window mode ends) and Turn On from the device, control only (iOS + Android) ([03f1a38](https://github.com/raiseCatError/meowdisplay/commit/03f1a38bfc9a8472f8f66f68877fcb348e4f085a))
* **window-mode:** Stage Manager — owner-confirmed Turn Off Stage Manager from a strip pane (control only, turned back on when Window mode ends or at next launch), optional Turn Off During Window Mode in Mac Settings ▸ System (off by default, confirmed), the Mac's Stage Manager state sent to receivers; no capture is started for a window in the strip (it could spoil later captures, SCStreamError -3811/-3812) — it starts once the window is on the stage ([54db3e4](https://github.com/raiseCatError/meowdisplay/commit/54db3e49e32d793305910fa7d1e13fb43e24bb66))
* **android:** Stage Peek core port with shared vectors; Window Switcher preference (schema 20) ([051bf68](https://github.com/raiseCatError/meowdisplay/commit/051bf68803b66b841b6a46b04e8675fce5721597))
* **android:** Stage Peek gallery scrolls over its cards, Close Window by swipe or X with the Mac's result, Compact Dock band, adaptive gallery columns ([8aacf06](https://github.com/raiseCatError/meowdisplay/commit/8aacf068c05f311416bf1e6147ece6bb4ac31792))
* **android-core:** Stage Peek search, still planner, app catalog, displays and launch on the wire (same vectors as Swift) ([633eca3](https://github.com/raiseCatError/meowdisplay/commit/633eca3e88f3ba6bd1d4c43bda002780d87854d0))
* **android:** Stage Peek window switcher in Window mode, Switch to Window view prompt, Window Switcher settings ([682c93f](https://github.com/raiseCatError/meowdisplay/commit/682c93fbf1432658fd418477aadfe084cf4d2441))
* **ios:** start iPad on the radial bottom-right Custom layout ([4e476d3](https://github.com/raiseCatError/meowdisplay/commit/4e476d322c45a389dd341b621fa21de8034f1f05))
* **android:** Streaming Profile, Priority, Maximum FPS, Mirror Display, Extend Shape, Video, Resync, Switched Out, Update Required ([6764ef6](https://github.com/raiseCatError/meowdisplay/commit/6764ef6d9a83d347ac8e273214f91950f1101cc4))
* **remote:** Tailscale discovery on the Mac (status --json on request: own name, peer suggestions) and connection guidance on Android and iOS ([1f3a98a](https://github.com/raiseCatError/meowdisplay/commit/1f3a98ae4891efdfd57d111bc529580073629fa0))
* tell several people's sessions on one Mac apart ([ce026d5](https://github.com/raiseCatError/meowdisplay/commit/ce026d55c9db4012db22a40960932b9ade3459c3))
* **ios-peek:** the grown apps bar shows each app's name under its icon, as in Launchpad ([63c3c46](https://github.com/raiseCatError/meowdisplay/commit/63c3c46feccd55e4b4841149185530adc4365518))
* **android:** the live receiver screen with input, viewport and Settings ([b57aa81](https://github.com/raiseCatError/meowdisplay/commit/b57aa8131df46abf88f99277576a4f6fb5ad2700))
* **receiver:** the Remote recovery schedule, ported from Android (F8, step 1) ([e6d2d7e](https://github.com/raiseCatError/meowdisplay/commit/e6d2d7e327aa9227502f79e638ebf21600d849de))
* **ios:** the roomy control layout follows the window, not the device ([ab850e3](https://github.com/raiseCatError/meowdisplay/commit/ab850e39790fc41204c3a50762666cb662879398))
* **ios:** the screen stays awake only while a Mac's picture is watched (30 s grace for reconnects); Auto-Lock as usual on Home, in Settings, in the background and after a failed connection; Keep Screen Awake While Streaming in Settings ▸ General ([185fa54](https://github.com/raiseCatError/meowdisplay/commit/185fa5420a62eba27b6173773396db9bcfa4fdcc))
* **shield:** Touch ID (or the login password on the same sheet) removes the Privacy Shield when the Mac has it; setting Remove With Touch ID; the Touch ID sheet is kept off devices like the password dialog ([009582f](https://github.com/raiseCatError/meowdisplay/commit/009582fbeba7adf7ae12efca936795fabc477637))
* **ios:** Touch Style setting (Natural Touch / Classic), Smart Touch under Classic only, live switch without reconnect, one-time Natural Touch hint ([0077b4c](https://github.com/raiseCatError/meowdisplay/commit/0077b4c329af5d29a352789e50f0ac2a7a8133a8))
* **window-mode:** Trackpad cursor per pane — always shown in the focused pane, kept on its picture, starts in the middle and comes back where it was per pane and tab ([d846d63](https://github.com/raiseCatError/meowdisplay/commit/d846d6320f2c35086e70e63b944b98978eefd1f4))
* **android:** Try the Demo, a sample Mac on the device with the real controls ([213a0a5](https://github.com/raiseCatError/meowdisplay/commit/213a0a5a6cb89cb8cb8aaebbf8ea70a00411bd15))
* **window-mode:** turn panes freely with two fingers — any whole-degree angle, the window point under the fingers stays put, magnet at right angles with Snap Rotation, instant turned preview; menu Rotate steps to the next right angle (Mac + iOS) ([c8923d1](https://github.com/raiseCatError/meowdisplay/commit/c8923d1dcff8b2848e99302cec5a76ed79fec04f))
* **android:** turn panes freely with two fingers — any whole-degree angle, window point under the fingers stays put, magnet at right angles with Snap Rotation, turned instant preview (parity with iOS) ([b8b84fd](https://github.com/raiseCatError/meowdisplay/commit/b8b84fdb623f7e8c93a5faa21a47e9525e75a4a6))
* **files:** two-way Remote Finder on iPhone and iPad — Save to Device and Share (files and whole folders, through the system picker and share sheet, copies removed afterwards), uploads of files and folders with Keep Both / Replace / Skip (for all) and folder Merge, a transfers list with progress, speed, cancel and retry (downloads resume), new folder, rename, duplicate, copy/move and paste, compress/expand, Move to Trash with Undo, Get Info, Open With the Mac's apps, favorites, session-only recents, sort/filter/hidden files, select mode with batch actions, and the grant shown under the title with Ask the Mac for more; movies and audio stream with seeking, PDFs show their pages, images come at full size and other documents open in Quick Look (only with download); no endless spinners (timeouts with Try Again); upload parts stay under the 32 KB control limit; workspace events reach the main actor in order; end-to-end tests against the Mac's browser ([f843036](https://github.com/raiseCatError/meowdisplay/commit/f843036326174f395beee3381e35f94b1d9025c0))
* **android:** two-way Remote Finder — Save to Device through the system picker (a file, or several and whole folders into a chosen folder), Share through the share sheet with read-only content URIs from the app's own FileProvider, uploads of picked documents and folder trees with Keep Both / Replace / Skip (for the rest) and folder Merge, a transfers list with progress, speed, cancel and retry (downloads resume after the last verified range), new folder, rename, duplicate, copy/move and paste, compress/expand, Move to Trash with Undo, Get Info, Open With the Mac's apps, favorites, session-only recents, sort/filter/hidden files, Select with batch actions and the grant under the title with Ask the Mac; movies and audio stream with seeking (MediaDataSource with read-ahead), PDFs show their pages (PdfRenderer), images come at full size; timeouts with Try Again; the demo Mac is view-only; core tests against a fake Mac ([262fc12](https://github.com/raiseCatError/meowdisplay/commit/262fc12007550c527e2cfdf191b59fa659814ada))
* typing strip on the iOS keyboard and Mac text-caret follow for Zoom While Typing ([d3a7469](https://github.com/raiseCatError/meowdisplay/commit/d3a74697c28fb10b3166fbdee5a79b82d5f6cf4d))
* **android:** typing strip on the keyboard and caret-following Zoom While Typing ([187681a](https://github.com/raiseCatError/meowdisplay/commit/187681a7af85e4132762149de508a3d0ba1b7b1e))
* **android:** Unified Clipboard on Android — ClipboardModel (twin of the iOS client), system clipboard adapter (focus-only reads, sensitive copies skipped, Mac copies marked remote and ours), Settings ▸ Clipboard, prompts over the picture, Save/Share of the Mac's copied files ([395cce8](https://github.com/raiseCatError/meowdisplay/commit/395cce8f58ffb54318340677c299aa0bd6591e80))
* **clipboard:** Unified Clipboard sync engine — events by origin and sequence with causal context, Lamport tie-break, echo/duplicate/older rules, verified ranged blob reads; Swift + Kotlin with shared vectors ([0e3c324](https://github.com/raiseCatError/meowdisplay/commit/0e3c324357d2e814070c4ec5249855cc88f63218))
* **mac:** use this Mac as a display from MeowDisplay itself ([c9e8248](https://github.com/raiseCatError/meowdisplay/commit/c9e8248f96bb3cef2c33784a4c4ff951edbe38fb))
* **connect:** when a dial to a device stalls, the Mac checks whether macOS Local Network privacy blocks it, says so with the fix, and advertises it (lnd) so iPhone, iPad and Android explain why Connect can't finish ([dc36bd2](https://github.com/raiseCatError/meowdisplay/commit/dc36bd230b77e472f008db2583ac57c57dc545d5))
* **android:** Window mode catches up with iOS — Stage Peek in every mode (Dock-style column, search pill, app carousel, two-column gallery, Displays, Launchpad), hold a card to drag it onto a pane or the desktop with a Cancel zone, tab labels with hold-to-drag and a floating pane menu (Fullscreen on This Device, Minimize/Close on Mac, View Full Screen for desktop panes), local fullscreen strip, per-pane pinch zoom, empty panes close up, desktop panes on the wire; no-display fallback drop on both platforms ([53673de](https://github.com/raiseCatError/meowdisplay/commit/53673dea2c20e98e179a9e828804ba00b9bfd6b0))
* **ios, mac-receiver:** Window mode on iPhone, iPad and Mac Receiver; iOS hardware input ([f6b9904](https://github.com/raiseCatError/meowdisplay/commit/f6b9904a381c0bfbb54f98ddb767c414f61817a3))
* **android:** Window mode UI, Home while connected, hardware mouse and keys ([77eb322](https://github.com/raiseCatError/meowdisplay/commit/77eb322ddc68819f3a2215dfcbd6af82f8d7ff66))
* **mac:** Window mode — native per-window capture composited per receiver ([686a652](https://github.com/raiseCatError/meowdisplay/commit/686a652bd83e049a9edd93bfd5e1276783450737))
* **android:** workspace engine port, window protocol client, receiver Connect ([314a38b](https://github.com/raiseCatError/meowdisplay/commit/314a38bfde2144eb0a39fabac789fec8426903eb))

### Bug Fixes

* **clipboard:** a blob range accepts no more than its read asked for, so a peer can't push a whole declared blob into memory (security review) ([e6553ca](https://github.com/raiseCatError/meowdisplay/commit/e6553ca4796607387b63071788fb794a71bb1859))
* **clipboard:** a device sends copies only in its own name and its claims about others are clamped to what the Mac saw; declared sizes capped at parse; files received onto the Mac are quarantined (security review) ([415c7ae](https://github.com/raiseCatError/meowdisplay/commit/415c7ae5f77219e923d124590451d9bda7584c58))
* **files:** a download retried after a damaged range resumes after the last range that matched its digest, not after the bytes received (which kept the damaged part) ([7df5f68](https://github.com/raiseCatError/meowdisplay/commit/7df5f68ecde5c90c86288ddc9b4d3697c1a661e4))
* **capture:** a fresh content request goes out beside one that started before the display existed (at most two out) instead of queuing behind it in replayd; callers reacting to the same change within 50 ms share one request ([ed34d39](https://github.com/raiseCatError/meowdisplay/commit/ed34d39fe01fb180a76bb8ad1feba09081fb5312))
* **remote:** a hostname's last label is never all digits, so 999.1.1.1 or 1.2.3 is rejected as a mistyped address on Mac, iPhone and Android; shared vectors ([cf20d5b](https://github.com/raiseCatError/meowdisplay/commit/cf20d5b4a1a29dda1a196b0f901e5e93077448ba))
* **android:** a local Wi-Fi session that drops falls back to Remote when the Mac has a saved address ([8890ead](https://github.com/raiseCatError/meowdisplay/commit/8890ead7c97c0bd4b43810458ad920dc77cfc071))
* **devices:** a Mac's user name drops bidi overrides, format characters, separators and private-use characters on Android as on Apple platforms, so it can't disguise itself as another Mac's ID (security review) ([ec6c4f7](https://github.com/raiseCatError/meowdisplay/commit/ec6c4f7530d6529ddcf09ea541cb1b4097e9bfe2))
* **touch:** a Natural hold on the Mac display's left edge parks the pointer there (Stage Manager can appear) instead of right-clicking; Window Switcher UI test ([dde8a7b](https://github.com/raiseCatError/meowdisplay/commit/dde8a7ba5873f14db4eb702b2b3b38a01d31be23))
* **extend:** a new display is found in the first answer from any request started after it was created, even when macOS's reconfiguration notices invalidate answers meanwhile (with AltTab flooding replayd, that answer came after 5 s; the replacement took 20 s) ([0ea6ebf](https://github.com/raiseCatError/meowdisplay/commit/0ea6ebf61697abbe76bf9f61ac0fcac6e591485a))
* **android:** a non-P-256 key at a saved address is a different Mac ([b42c492](https://github.com/raiseCatError/meowdisplay/commit/b42c492cb9e9ca689bf968e7e8c74934f8e65f6f))
* **receiver:** a replaced connection's late error or EOF never drops the new session ([32e0bce](https://github.com/raiseCatError/meowdisplay/commit/32e0bce358c9c10afdea9ff385ca02dbe9a8fc8b))
* **pairing:** a silent peer frees the responder at the reveal deadline ([c0f7eb1](https://github.com/raiseCatError/meowdisplay/commit/c0f7eb13443851c91457793cd28696d31e1124be))
* **stage-peek:** a tap fills the tile being switched (active, only, else first waiting) and never adds a tile; Switch to Window view prompt leaves by itself after 8 s ([3c54b53](https://github.com/raiseCatError/meowdisplay/commit/3c54b5361a655f96f4b67d3279b94bc6830a9357))
* **window-mode:** a tile refused as a duplicate window becomes an empty pane, labelled Empty ([96b5e92](https://github.com/raiseCatError/meowdisplay/commit/96b5e9288d177e8b337e74a23681bc62593c4924))
* **window-mode:** a tile the Mac refused asks for a window instead of staying blank ([8893d9d](https://github.com/raiseCatError/meowdisplay/commit/8893d9d6c62e5da6bc52f96c8c7ed0f8118b986f))
* **receivers:** a waiting Mac's approval holds only for its own connection ([8b8998a](https://github.com/raiseCatError/meowdisplay/commit/8b8998a219591c83e97323292c24333a8c6d2e4a))
* **window-mode:** a window macOS keeps paused though listed on the stage gets one fresh stream per change in the window, then stays honestly Paused (no restart loop; a single frame no longer resets the restart count); resumes on new frames or when the window moves, activates or leaves the strip ([40222cd](https://github.com/raiseCatError/meowdisplay/commit/40222cdfb2995784fa4b52ea89d937180479e57a))
* **window-mode:** a window's sheets ("Save changes?", alert and Open/Save panels) show in its pane and take presses there — macOS draws a sheet as its own window, so the pane captured the window without it and refused a tap on Don't Save as covered; sheets are matched by order, app and position, never listed on their own, captured beside their window and drawn through the same zoom and rotation ([6255cd8](https://github.com/raiseCatError/meowdisplay/commit/6255cd8d7c844bf8167c77257abdf3d965603e56))
* **mac:** a Window-mode tile stopped while starting never leaves its capture running ([f4fb256](https://github.com/raiseCatError/meowdisplay/commit/f4fb256c830bcf2591b297f49b0adf6a271cfbda))
* **receiver:** adopt an idle-time newcomer only after its pinned handshake ([c1ebf6e](https://github.com/raiseCatError/meowdisplay/commit/c1ebf6e46fb9a445ef312554727a7c545f677119))
* **android:** an imported layout can't borrow a built-in action's identity ([0839cc0](https://github.com/raiseCatError/meowdisplay/commit/0839cc0cfb5df4953fc938c58de8947a9aba133a))
* **pairing:** an unconfirmed pairing prompt never disrupts sessions; declined codes cool down ([dad5b23](https://github.com/raiseCatError/meowdisplay/commit/dad5b23b3ddb782532c3b214fa863d27d9ddd041))
* **android:** announce the display, not the window, and only when it changes ([6b35573](https://github.com/raiseCatError/meowdisplay/commit/6b35573a9101e39e2e62a74550ebf5ed8e9467c9))
* **mac:** answer a Remote Access knock that arrives over Tailscale/VPN at its source first, so a stale Bonjour entry can't shadow the working route; found with the Moto on cellular ([36a92fb](https://github.com/raiseCatError/meowdisplay/commit/36a92fb1561ffb1c4cf9dc7153af60869e528f3b))
* **android:** Back backgrounds a live session instead of ending it ([51536b1](https://github.com/raiseCatError/meowdisplay/commit/51536b1947db7d88d52a56f00f0c2e0c5b287ced))
* **mac:** back off when the Remote knock listener can't start ([0f685c9](https://github.com/raiseCatError/meowdisplay/commit/0f685c9bdceb6fbfd9406c1d2c1b8cb05c682ff6))
* **ios:** beside the pane menu bar, tabs shrink to the shown tab's icon and "+N" ([9a98a4b](https://github.com/raiseCatError/meowdisplay/commit/9a98a4b22afae7fd4461b10198c59108ad4bb208))
* **android:** blocked Macs never preempt, unadmitted Macs drive no UI ([db9f4c9](https://github.com/raiseCatError/meowdisplay/commit/db9f4c92f96f15bb2b7246283bc4314dc40fac78))
* **network:** bound unauthenticated pairing and knock connections ([733a8fa](https://github.com/raiseCatError/meowdisplay/commit/733a8fae8024d600acfdf770586fce854e7c1488))
* **android:** bound unauthenticated pairing connections ([314a100](https://github.com/raiseCatError/meowdisplay/commit/314a1005617363582cb2bb487ca0ef08d67b8a76))
* **android:** bound window thumbnails and app icons before decoding ([38f5ecd](https://github.com/raiseCatError/meowdisplay/commit/38f5ecd31e748eabf5c0a5737c1e464f9eac79fb))
* **ios:** build the edge-layout touch region from typed pieces ([18bc616](https://github.com/raiseCatError/meowdisplay/commit/18bc616166ba3ea87781dce0873efac3cc12d2af))
* **ios:** build the edge-layout touch region from typed pieces ([9512ef2](https://github.com/raiseCatError/meowdisplay/commit/9512ef291e9b96e303d257b3648a0f825b338dd6))
* **mac:** capture-service waits are bounded; own-window lookups share the broker ([aee630c](https://github.com/raiseCatError/meowdisplay/commit/aee630c0fc9deee2e5b0fb0e71a0776e1ebff2c7))
* **stage-manager:** cards for windows in Stage Manager's strip never show the strip's tilted thumbnail; they keep the last real picture (dimmed) or the app icon and say In Strip ([01cfd63](https://github.com/raiseCatError/meowdisplay/commit/01cfd63f60a22139bde95eaa2b53553b931b2809))
* **receivers:** choosing a window for a closed tile shows it ([03c90bc](https://github.com/raiseCatError/meowdisplay/commit/03c90bc3f8ec2f44148e7f01b06c53802f4f5b0f))
* **wire:** control messages over 32 KB travel in ordered parts (PROTOCOL.md 6.14) — receivers dropped every longer one, so Remote Finder previews loaded forever, many Stage Peek window stills never came and a pane's whole-source still for live zoom was lost; receivers advertise hello.chunks and reassemble in order, bounded (4 MiB, 4 in flight, 15 s) and digest-checked; shared vectors ([2879526](https://github.com/raiseCatError/meowdisplay/commit/287952615aff2e66edcc0099e56b25008a8a86f7))
* **receiver:** control shows as allowed only when the Mac allowed it ([bda4b1c](https://github.com/raiseCatError/meowdisplay/commit/bda4b1ceee287bec511fa2e0ba120330fae605f7))
* **privacy-shield:** crash showing the cover — SwiftUI no longer sizes any shield window; the notice panel's self-sizing looped (height 33/34 pt) until AppKit threw; covers are plain AppKit with a placed message; fixed-size Unlock and notice panels ([a97e13b](https://github.com/raiseCatError/meowdisplay/commit/a97e13be5f6bbcd2985570b459801142c4aca822))
* **mac:** Debug builds get their own main-executable UUID (no debug-dylib stub) so macOS Local Network privacy can match the grant; startup step timings in the log; device test that connects the iPhone to the paired Mac ([ebb37cf](https://github.com/raiseCatError/meowdisplay/commit/ebb37cf01192632ac52c96c94fe70e670b456ef3))
* **ios:** declare 3B52.1 for the metadata of files picked for upload ([0d526d2](https://github.com/raiseCatError/meowdisplay/commit/0d526d25d1cb126cbbcd6c2f64e41e5a64c11a7f))
* **workspace:** divider drags follow the finger and undo as one step; tile chrome stays clear of controls ([28a1ed4](https://github.com/raiseCatError/meowdisplay/commit/28a1ed4f140014489b428cef0fd71007922846d2))
* **mac:** don't advertise this Mac as a sender while it's a display ([02c605a](https://github.com/raiseCatError/meowdisplay/commit/02c605a454fb3fb6397e8bb21596e941ec1dfdfd))
* **remote-finder:** drop Mac file names that could leave their folder and keep every saved copy inside the export folder ([4b3114a](https://github.com/raiseCatError/meowdisplay/commit/4b3114a9a70de7dd1389254166b4c602fd1cb472))
* **receiver:** drop the Remote Access port field that changed nothing ([2343688](https://github.com/raiseCatError/meowdisplay/commit/2343688d99fabbcd76bffabe777fb021e3312893))
* end control, not just input, when a login session is switched out ([0f4dff9](https://github.com/raiseCatError/meowdisplay/commit/0f4dff9318fcf19d0dd694311d31293ce2844413))
* **release:** enforce manual iOS release and keep Android review on testing tracks ([d176b27](https://github.com/raiseCatError/meowdisplay/commit/d176b27443cc47237dd5368f1b5835988fd864e3))
* **stage-peek:** every new opening starts unfiltered — all windows, no app selected, no search — on iOS and Android; dismissal clears the temporary filters, preferences kept ([1d10689](https://github.com/raiseCatError/meowdisplay/commit/1d10689562179dd9a5116efd4c4f3e7b47c9931a))
* **stage-peek:** expanded gallery lightly blurs the Mac picture behind it (cards stay sharp); Reduce Transparency dims instead ([27c0bba](https://github.com/raiseCatError/meowdisplay/commit/27c0bbaa61d3bc61f0e3fddcf2e3af3075994d01))
* **mac:** explain a standalone receiver opened while this Mac is a display ([6197267](https://github.com/raiseCatError/meowdisplay/commit/61972679d85fa50e695ba14f8133ce0b5e3d9003))
* **ios:** expose tray controls as buttons to VoiceOver, Voice Control and Switch Control ([8b11d1e](https://github.com/raiseCatError/meowdisplay/commit/8b11d1ea7741054a1edb825a56b81c4accf3c123))
* **android:** first session gets the Request Input prompt and View Only UI ([da9a446](https://github.com/raiseCatError/meowdisplay/commit/da9a44632c1d44391378bdc914c429b34982f39e))
* **ios:** fit the iPhone Main Tray to the screen ([994a2d3](https://github.com/raiseCatError/meowdisplay/commit/994a2d326de86ba3fa0129debdee514e81589792))
* **consent:** grant prompts never take focus, have no Return default and answer only the person at the Mac ([1c66a99](https://github.com/raiseCatError/meowdisplay/commit/1c66a99cb38b5dc612178064bb4639419b05abce))
* **android:** hardware video decoding on decoders without low-latency mode ([381adce](https://github.com/raiseCatError/meowdisplay/commit/381adce24a674a72fb05482273e874cec8c556c2))
* **window-mode:** hide Add to Current Stage until it works; Show on Mac is back next to Turn Off Stage Manager ([41a3cbe](https://github.com/raiseCatError/meowdisplay/commit/41a3cbe2b93e146ec85544845926746195d65d33))
* **ios:** home Connect/Wake & Connect label never truncates; footer links on one row as plain tinted text; Touch Style UI test skips on a device set to Trackpad ([36d8c1b](https://github.com/raiseCatError/meowdisplay/commit/36d8c1b67bf91168d404de59c0239c36a1be7a3a))
* **ios:** home row buttons keep their natural width (no overflow), ••• is a plain icon; checked on iPhone ([baf0f73](https://github.com/raiseCatError/meowdisplay/commit/baf0f73874ca006453ebcbc21b4fb2fcf631f1e9))
* **controls:** imported layouts can't impersonate built-in actions (F3) ([c347704](https://github.com/raiseCatError/meowdisplay/commit/c347704e578a18c4a9275105f4cc1f6722b88b7c))
* **window-mode:** in View Only a touch meant for the Mac never leaves the device and shows Request Control inside the selected pane (selecting a pane, pan and zoom stay local; Macs reporting control state must have granted it; older Macs unchanged); existing request flow, no replay ([058bbe4](https://github.com/raiseCatError/meowdisplay/commit/058bbe4b1f143766209d0ba0e0d2f5202c08da35))
* **stage-manager:** in View Only, Stage Manager on/off asks for control in place (Settings and the pane's Turn Off) instead of sending an action the Mac drops; iOS canControlMac now follows the Mac's confirmed control, not just a live session; Android Settings gets the same inline Request Control ([c39f839](https://github.com/raiseCatError/meowdisplay/commit/c39f8393a52ee29a6fb035e0a7802c1870c2bea4))
* **android:** in View Only, tapping another pane selects it instead of asking for control ([045072c](https://github.com/raiseCatError/meowdisplay/commit/045072c91eb4e9102199d96bc8c1c5c1e291591e))
* **android-window-mode:** inline Request Control in a paused pane sits on a chip, readable over the paused picture ([752f3c3](https://github.com/raiseCatError/meowdisplay/commit/752f3c3329d11879936680a18320c27c6e51268c))
* iOS code measures time with CACurrentMediaTime (no undeclared required-reason API, so the privacy manifest test passes); Android clears its sent clipboard copies at start ([4bdf11b](https://github.com/raiseCatError/meowdisplay/commit/4bdf11b00fa3b6ffa1ccaca7ad3564a6c2f4de57))
* **window-mode:** iPhone instant zoom shows the pane's whole-source still where the moved picture doesn't reach and hands over when the Mac's frame with the final view is out (bounded); the final zoom is sent as the fingers lift; window stills and Remote Finder previews stay under the 1 MiB control-message limit ([d6935a0](https://github.com/raiseCatError/meowdisplay/commit/d6935a0690f843b28d1a855a290549e855a3595a))
* **security:** keep each role's approval policy and peer data separate ([532380f](https://github.com/raiseCatError/meowdisplay/commit/532380f1a435d9a2d6698bf04063a147b6dd0bd4))
* **ios:** keep the Demo Mode banner usable at large text sizes ([2aae709](https://github.com/raiseCatError/meowdisplay/commit/2aae7090c6e15702b4542b82e3e765e960677b68))
* **mac:** keep the display awake while a device watches — a sleeping display stopped every capture (panes retried until they gave up) once the 60 s stabilization hold ran out on an idle or shielded Mac ([c9af421](https://github.com/raiseCatError/meowdisplay/commit/c9af4211e5ad8202bac1d466de3bbeb32ac9972e))
* **receiver:** keep the pending-connection deadline buildable on macOS 12 ([ed940b1](https://github.com/raiseCatError/meowdisplay/commit/ed940b11e0f79310694c7f2116ed43dee9bf5264))
* **security:** keep the receiver lock in the user's own folder and fail closed ([a0bd044](https://github.com/raiseCatError/meowdisplay/commit/a0bd044ea8f84aa528f3a87662d273c97ad4e200))
* **mac:** keep the refused-Mirror notice true for a device already mirroring ([4f4fbb9](https://github.com/raiseCatError/meowdisplay/commit/4f4fbb976514fcd40dd37a6503eb011e09c951cc))
* **ios:** keep the shortcut palette with the tray when Avoid Notch moves it ([ca9eea1](https://github.com/raiseCatError/meowdisplay/commit/ca9eea16cea0a805065923c20475954c38a1c3b3))
* **android:** keep the video surface alive and bound cursor sprites ([9ef17b2](https://github.com/raiseCatError/meowdisplay/commit/9ef17b2da4f4814b6cfd31d97d787dcbd5f13267))
* **touch,android:** left-edge Natural hold parks the pointer instead of right-clicking; shared fixture case ([01b0897](https://github.com/raiseCatError/meowdisplay/commit/01b0897605e5515a142556056503fe5bbc48f0be))
* **android:** live picture is immersive; tile pills stay clear of the cutout ([6310f82](https://github.com/raiseCatError/meowdisplay/commit/6310f825dab7f1f3193ac30d96daa029880125e6))
* **copy:** local network permission prompts say Wi-Fi, and the Mac's names every kind of receiver it connects to ([68e4f00](https://github.com/raiseCatError/meowdisplay/commit/68e4f00a9a03443f7c9786e0059433d3b4520e3d))
* **mac:** lock the sender state its async paths write off the queue (C8) ([f49b628](https://github.com/raiseCatError/meowdisplay/commit/f49b628d7b3a837fb102a5a8e4d743a82aad1cf5))
* **window-mode:** log window actions the Mac ignores because the session has no control ([6f7e313](https://github.com/raiseCatError/meowdisplay/commit/6f7e313a9fc44a85a2521d7c15b0db56df0e2892))
* **remote:** Mac-initiated Remote dials reach the media port; Forget clears a receiver's hints ([756a787](https://github.com/raiseCatError/meowdisplay/commit/756a78753dd8ecd2f2aef44278382ae63089c54b))
* **logs:** mask addresses, Tailscale names and device IDs in app logs ([0706714](https://github.com/raiseCatError/meowdisplay/commit/07067142f06d797449c720fb4e4cb01144f09207))
* **mac:** match a link-local gateway that carries the kernel's embedded scope ([46347d0](https://github.com/raiseCatError/meowdisplay/commit/46347d04c3736181ff0f1656882a4e1518d85d74))
* **android:** match the iPhone fixes from physical QA ([d71b49f](https://github.com/raiseCatError/meowdisplay/commit/d71b49fc9ca231a417c870536c92b55f436c25df))
* **touch:** Natural Touch hint never passes taps to the Mac (Android), and its timer runs only while it can be seen ([239982e](https://github.com/raiseCatError/meowdisplay/commit/239982e469573fc454b6668e631a79f3b0ae3291))
* never let an advertisement rename or join another Mac's group ([ae6729c](https://github.com/raiseCatError/meowdisplay/commit/ae6729c2bcca47ef7b37d8402dae9b08de20d0eb))
* **ci:** never trust recorded release state as evidence for publication ([e894dd5](https://github.com/raiseCatError/meowdisplay/commit/e894dd58eba9a9565145fac2cc3f4cb3ac34a6a2))
* **android:** never write to the media socket on the caller's thread ([b2c5119](https://github.com/raiseCatError/meowdisplay/commit/b2c51193f34ccfedf59c947857dfacb567c106c8))
* **mac:** no crash when a press lands outside the target window ([3bc5c28](https://github.com/raiseCatError/meowdisplay/commit/3bc5c287cb53fdff693246ed66692d975a4753c0))
* **rulesets:** no GitHub Actions bypass actor; validate every file before applying ([df792e6](https://github.com/raiseCatError/meowdisplay/commit/df792e65612f80786bcae90a73ce0f9ec74ae9ac))
* **window-mode:** no stale 'Choose a window' over a live pane; Waiting and Reconnecting show a live spinner ([3a5b3c7](https://github.com/raiseCatError/meowdisplay/commit/3a5b3c7f9b48019f89497dfb1b33fb512f14872d))
* **window-mode:** no whole-picture zoom in Window mode ([fad0329](https://github.com/raiseCatError/meowdisplay/commit/fad032964d9ac39c0fec1de1da6e67f8aba5260f))
* **privacy-shield:** nothing a device sends changes the Mac while it asks for the password; the cover can't be removed behind the owner's back ([6fc9321](https://github.com/raiseCatError/meowdisplay/commit/6fc932131ce9c59e98e4090ac0806991d4288a24))
* **android:** one address can't hold every media handshake slot ([b389dba](https://github.com/raiseCatError/meowdisplay/commit/b389dba09d5fec353665d666250d7383987f23f6))
* **mac:** one display-awake assertion counted across viewers; released with the last viewer, on sender stop, when Screen Recording is revoked and while switched out ([3c15edd](https://github.com/raiseCatError/meowdisplay/commit/3c15edd6eb6ce9a17e98c68ecd08a151d2d4e302))
* **receiver:** one Mac receiver owns the ports, in either launch order ([d91ccdd](https://github.com/raiseCatError/meowdisplay/commit/d91ccdd9a3326820bea4f290377172fa1803db98))
* **capture:** one shared, cached request for ScreenCaptureKit content (one in flight app-wide, answers reused until displays or shield windows change, bounded and cancellable waits); Extend lists its display and the shield windows from one answer instead of two; start traces with a per-session id from admission to first encoded frame ([e268f46](https://github.com/raiseCatError/meowdisplay/commit/e268f4634e23112071c478bd3aa40308d2a989b3))
* **receiver:** only an admitted session's chunked messages are assembled ([1abf65b](https://github.com/raiseCatError/meowdisplay/commit/1abf65bf6e3fa7c9e5ee3e58d050f60d59c609e5))
* **pairing:** only canonical P-256 identities, one peer per key (F1) ([7c5567b](https://github.com/raiseCatError/meowdisplay/commit/7c5567be7178760f1208f9e6f32a9830650ce43e))
* **android:** Pair over Remote hint names the Mac's real path (Settings, Devices, Open Pair over Remote) ([3802515](https://github.com/raiseCatError/meowdisplay/commit/38025153b61da04cdcb07974e80883ce25b9b015))
* **window-mode:** pane menu takes its natural height; the menu bar never shows the previous tab's app; live Rotate test ([a6d4523](https://github.com/raiseCatError/meowdisplay/commit/a6d4523627135ae59dd790e747e8200b5540fdbe))
* **window-mode:** panes capture their whole source and zoom when composing; Fit by default with 0.7x-8x zoom per pane; Stage Manager windows use their real frame and report paused instead of waiting forever; stalled captures restart with backoff, then fail with Retry ([6cc69d1](https://github.com/raiseCatError/meowdisplay/commit/6cc69d1c741e3ba1c1b22ffffefff1eb7c0d5d7e))
* **android:** panes Fit by default with 0.7x-8x zoom per pane centred on the fingers; instant zoom over the pane's whole-source still, handed over when the Mac's frame with the view is out; paused (Stage Manager strip), reconnecting and failed panes say so with Show on Mac and Retry; the demo Mac draws zoom and answers the new messages ([4366924](https://github.com/raiseCatError/meowdisplay/commit/43669248e41cf4e2852792f894b78ecc69402b27))
* **mac:** Personal Hotspot — QUIC that dies right after hello falls back to secure TCP ([4729b7c](https://github.com/raiseCatError/meowdisplay/commit/4729b7cb8f964f2f693622532ae30090ec70fbda))
* **stage-peek:** phones show two windows per row in the expanded gallery whatever the text size (one only below 254 pt), up to four in landscape; shared rule and vectors for iOS and Android; UI test measures the rendered columns ([5a5c562](https://github.com/raiseCatError/meowdisplay/commit/5a5c56268a3bbe4b646507a43a0c9661ba109280))
* **android:** pin only handshake-presentable keys, one peer per key ([29512b7](https://github.com/raiseCatError/meowdisplay/commit/29512b7780b6a9216a08cab06dc8c2d8b40a9c95))
* **files:** protected folders are matched case-insensitively ("library" is ~/Library on a case-insensitive volume); Files requests from several devices wait in line, each in a fresh panel whose Allow button wakes after 0.8 s, so a click can't answer a swapped-in question ([fdcb45a](https://github.com/raiseCatError/meowdisplay/commit/fdcb45ad41577ba4c85ab4607dd26cc33c28bb93))
* **video:** receivers recover from a lost picture with one keyframe request, not none or a storm ([f808d0f](https://github.com/raiseCatError/meowdisplay/commit/f808d0f11c4bff2d5800582971f4645e4c37cbac))
* **window-mode:** reconnects — the menu bar asks again after a reconnect even for the same pane and app; Remote Finder's Allow for This Session lasts for the device's session (a hotspot TCP or cable swap doesn't ask again), and flipping the Files switch makes every device ask again ([ff8660f](https://github.com/raiseCatError/meowdisplay/commit/ff8660fa4cba332e43fb3594416b3fadce51b64e))
* **android-pins:** refuse Mac ids that use the pairing-date key prefix ([28405df](https://github.com/raiseCatError/meowdisplay/commit/28405dfaffc2b77b4415896da1bdac4110593588))
* **rulesets:** release-state fails closed; installer reports partial state ([3001885](https://github.com/raiseCatError/meowdisplay/commit/30018855412568aff277b4c45c4d34376f80b956))
* **files:** Remote Finder writes never touch hidden items and reads follow no symlink swaps ([1bd2370](https://github.com/raiseCatError/meowdisplay/commit/1bd2370e06e70a4451851aced89493f69e28252a))
* **mac:** requests in flight after a Files revoke hear revoked, not asking ([f2418db](https://github.com/raiseCatError/meowdisplay/commit/f2418db68e1e0d872e23d467b59029e7614a5a3a))
* reset native gesture bookkeeping when an input grant ends ([a29c1f5](https://github.com/raiseCatError/meowdisplay/commit/a29c1f5079f9abd7c59a9e4398f7a3d738620189))
* **release:** resumed publication needs the final approval and live re-verification ([1f36e0d](https://github.com/raiseCatError/meowdisplay/commit/1f36e0da217ce0bc71b63ca7b7cbc31914ae2929))
* **mac:** run the Tailscale CLI only when Tailscale signed it (B7) ([05f119c](https://github.com/raiseCatError/meowdisplay/commit/05f119c0f52f8e67da6975536e43ca87ce40787b))
* **remote-finder, iOS:** Save and Share present the system picker and share sheet from the top view controller (inside a SwiftUI sheet they showed nothing and the copies were deleted early), shared copies kept a minute; a progress bar with Cancel while copies are prepared and Saved/Shared feedback; cleaner preview actions (Save, Share, Folder; one Open on Mac button, hold to choose the app) ([60dd727](https://github.com/raiseCatError/meowdisplay/commit/60dd72752a879766681236a050ef789593200925))
* **qa:** Save to Device no longer crashes, Save/Share copies reach the device, peek controls stay put; apps bar grows Launchpad-style ([b94abf6](https://github.com/raiseCatError/meowdisplay/commit/b94abf6f3dbc4046b9feb07b6357ef4396342023))
* **ios:** screen size, panel scale and frame rate come from the app's own scene, not UIScreen.main (foldables, external displays, Stage Manager) ([ee6f5c2](https://github.com/raiseCatError/meowdisplay/commit/ee6f5c2dc0af1b07d7c1efe6145091259f601826))
* **ios:** screen-awake timing uses CACurrentMediaTime (systemUptime is an undeclared required-reason API); tests follow the schema-21 defaults (Classic, phones in Trackpad) ([a8d12da](https://github.com/raiseCatError/meowdisplay/commit/a8d12da08ca1fa7acac027b3632cbbb00d7bce84))
* **ipad-qa:** scrolling, peek drags and Save/Share from the owner's iPad QA (2026-10-31) ([cdeda71](https://github.com/raiseCatError/meowdisplay/commit/cdeda71923d1a6fa59dcb25e112d89b1c808343d))
* **receiver:** settings from a newer build survive running an older one ([669cbdb](https://github.com/raiseCatError/meowdisplay/commit/669cbdb6f67480a44e2411d07fab0b5071323e81))
* **ios:** Settings is a stack in narrow regular-width windows ([d7b3f26](https://github.com/raiseCatError/meowdisplay/commit/d7b3f26361137c375466693a335a7222999951de))
* **ios:** Settings keeps a way back to its list in narrow regular-width windows ([b48f420](https://github.com/raiseCatError/meowdisplay/commit/b48f420f3462516c4943c5cc3a3a5a14b1e6a95b))
* **ios:** Show on Mac for minimized tiles, landscape tray clear of the notch, Request Control hints ([dfd8207](https://github.com/raiseCatError/meowdisplay/commit/dfd82078402dc43980f58c741a0a4ca28a39c8d3))
* **ios:** show Return to upgraders whose Function Tray is untouched ([f81898b](https://github.com/raiseCatError/meowdisplay/commit/f81898ba6dd55271ba09dad67432ca944d6db283))
* **ios:** show the keyboard bar in Demo Mode ([45432b3](https://github.com/raiseCatError/meowdisplay/commit/45432b3b417ec61f1de413251a79ce2a18aed408))
* **stage-peek:** sideways swipes at finger speed flick instead of scrubbing; the expanded gallery stays between the controls; Android peek clears the Control Tray and keeps its own dialogs open ([31d110b](https://github.com/raiseCatError/meowdisplay/commit/31d110bd8dc69064afdf6a1053767bbf76aaee03))
* **menus:** stale-reply check is nonisolated so the Mac tests compile ([32d71a1](https://github.com/raiseCatError/meowdisplay/commit/32d71a190696b655a8f727e8ef9ccca05340e8d2))
* **mac:** start the arrangement restore window on the first tick ([4737a50](https://github.com/raiseCatError/meowdisplay/commit/4737a50b67bdd7a11cbe0cfff2c789f96ded897c))
* **window-mode:** startup follows the session through the hotspot TCP hot swap, so Window mode starts and the picker lists windows ([f4a6f91](https://github.com/raiseCatError/meowdisplay/commit/f4a6f917afa55b74860001ceab2b89f8eccdc214))
* **rulesets:** state the pull-request settings GitHub keeps on the live rulesets ([ed5e741](https://github.com/raiseCatError/meowdisplay/commit/ed5e741255fa56490e32477f0e426039df002705))
* **android:** stopping the media listener lets the goodbye reach the Mac ([987d653](https://github.com/raiseCatError/meowdisplay/commit/987d653a2ac39367d4ec761a2db2f89e9cd6f401))
* **input:** tap-then-drag presses where the finger came down ([12eef6e](https://github.com/raiseCatError/meowdisplay/commit/12eef6effe2c69388903d14d8990897cda5e53ab))
* **consent:** the clipboard prompt follows the same rules as the other grant prompts ([30ece43](https://github.com/raiseCatError/meowdisplay/commit/30ece4344fcb99bb596aaef6a6191cad1f425806))
* **privacy-shield:** the cover never drops during reconnects or mode switches; Lock Mac from iPhone, iPad and Android; Full Desktop defaults to Mirror ([ff74ca5](https://github.com/raiseCatError/meowdisplay/commit/ff74ca53991358079b03b785f4c7e98c59369db2))
* **privacy-shield:** the cover stays above every app window while macOS asks for the administrator password (it dropped to normal level, showing the screen before authentication) and returns to the top after 60 s; a device connecting after a local reveal brings the cover back, so the 'on' it is told is true (security review) ([3324ad5](https://github.com/raiseCatError/meowdisplay/commit/3324ad53500a2e7458f257bcb6c7ec120ea7c6c0))
* **release:** the dry run never uses secrets after a failed environment check ([774858d](https://github.com/raiseCatError/meowdisplay/commit/774858dfcbcb7373168a62ba0696d73b458257eb))
* **remote:** the filter's rejection reason is an Error (Swift.Result needs one) ([e7cccf5](https://github.com/raiseCatError/meowdisplay/commit/e7cccf56af6b1715dcc71d832908b0fbd52aca1f))
* **stage-peek:** the grown apps bar stops above Expand and Close so they stay usable; Compact shrinks the bar first; tapping All Apps' bottom handle closes it ([9b8ba92](https://github.com/raiseCatError/meowdisplay/commit/9b8ba9267d0c872a8520bf66277991cf951df2b7))
* **window-mode:** the instant preview moves only the window's own outline, so a turned pane's empty box corners no longer smear dark shapes over the picture while turning or panning (iOS + Android) ([86092d3](https://github.com/raiseCatError/meowdisplay/commit/86092d35f4e64f670a96e4b5afef07bb746426d3))
* **window-mode:** the Mac cursor keeps its shape in panes — it was sized against the Mac display's shape on a phone-shaped canvas and stretched; Window-mode cursor messages carry the pane's scale and rotation, cursorImg its size in points, and iPhone and Android draw it from those (bounded 16–44 pt, turned with the pane; Android draws it in Window mode unless a mouse pointer hovers); live panes fetch their whole-source still before the first pinch; zoom and still timings logged ([b569346](https://github.com/raiseCatError/meowdisplay/commit/b569346e48cc562641e44b6f1139c5b73248b4de))
* **android-menus:** the menu bar never shows the previous tab's app; asks again up to three times ([5116572](https://github.com/raiseCatError/meowdisplay/commit/51165723f8d42c75fd5dcc99dafdaaf8d399043f))
* **window-mode:** the pane menu always fits on screen; inline Request Control in it ([b604745](https://github.com/raiseCatError/meowdisplay/commit/b6047458c6181623387a22d8db939f8755cce6ff))
* **android:** the screen stays on only while the picture is watched ([adbaeae](https://github.com/raiseCatError/meowdisplay/commit/adbaeae76687b27f436e97fdcff23736a9f815af))
* **android:** the View Only pill follows Window mode and pane selection ([3eaf714](https://github.com/raiseCatError/meowdisplay/commit/3eaf7144c1ca19bf63bef7da626e9a83fd9e8c4c))
* **stage-peek,ios:** toolbar lifts above the controls under it (collided with the settings button on iPhone); Full Desktop subtitle unclipped; on-device UI test against a live Mac ([c2c10a6](https://github.com/raiseCatError/meowdisplay/commit/c2c10a6fa873b8b86fa21d4988705d4d1f8bd691))
* **window-mode:** Turn Off Stage Manager runs the owner's two Shortcuts (macOS's own Set Stage Manager action) instead of writing the preference, which macOS didn't apply in the lab (unchanged 3 s later, 27.0); it waits for the change and reports 'failed' when macOS didn't apply it; devices offer the button only when the Mac says ready and otherwise explain where to set it up (workspaceState stageManagerControl); Mac Settings ▸ System ▸ Stage Manager has the setup steps; a window back from the strip gets a fresh stream after 2 s instead of 6 ([8902a1b](https://github.com/raiseCatError/meowdisplay/commit/8902a1bfcbf10fff284097b0c42058423f588723))
* **ios:** typing strip sits on its own material bar so the echo never blends into the Mac picture; UI test for the strip echo, checked on iPhone ([45da72f](https://github.com/raiseCatError/meowdisplay/commit/45da72f07bb2a9f74357c3d50e8e22d2deffc53a))
* **ios:** Undo/Redo stays a column in the landscape corner; the pane menu bar shares the label row ([1574838](https://github.com/raiseCatError/meowdisplay/commit/1574838a6c361ac0071a142143e4d22cb05706d8))
* **android:** update button opens our own Play listing; unauthenticated Switched Out claims can't hide a paired Mac ([34197e4](https://github.com/raiseCatError/meowdisplay/commit/34197e49b6894e01fc0812f045f0ac8b66395850))
* **release:** verify the Android upload signature without -strict, and build the first Play bundle locally ([d3cb067](https://github.com/raiseCatError/meowdisplay/commit/d3cb06729ab438816ee07d990ef912ee8d27ccea))
* **android-window-mode:** View Only Request Control pill shows inside the selected pane (same request flow and states), not at the screen bottom ([2747368](https://github.com/raiseCatError/meowdisplay/commit/274736857f92041295e1e0e5a432fa97493a1221))
* **security:** wake targets follow the authenticated Mac; spoofed discovery can't raise a trust failure ([51c8968](https://github.com/raiseCatError/meowdisplay/commit/51c8968056bdcd8bc82ea6f6b80f452bae10bc01))
* **mac:** Window mode hardening from the independent security review ([6b13ad7](https://github.com/raiseCatError/meowdisplay/commit/6b13ad795794ba29e11734e58a3eee63d7a92130))
* **mac:** Window mode input found on the phone: covered windows, Smart Touch, twin frames ([373ff6e](https://github.com/raiseCatError/meowdisplay/commit/373ff6ebca69e24663b84d8f71ad4fc082f09f3c))
* **mac:** window streams stay stopped while the display is paused ([b520942](https://github.com/raiseCatError/meowdisplay/commit/b52094264b152b42269fb4703b8c1ac8517cb688))
* **a11y:** with VoiceOver or TalkBack on, the Mac picture takes no touches until Direct Touch is turned on from its actions; activating it never clicks the Mac ([7f8a0f1](https://github.com/raiseCatError/meowdisplay/commit/7f8a0f1f7754807a624e1ef02e366093e2ada049))

### Performance Improvements

* **mac:** a session that never connected backs off its redials ([37b38d8](https://github.com/raiseCatError/meowdisplay/commit/37b38d88445e6ecaa523d8a96be6e9426592cbcb))
* **android:** entering or leaving picture-in-picture keeps the video surface ([4117517](https://github.com/raiseCatError/meowdisplay/commit/4117517355950025c7fe287287745a63dbccf216))
* **mac:** Mirror display lists share the capture service request ([9025f65](https://github.com/raiseCatError/meowdisplay/commit/9025f658c2c0f4052281701a43f4fbc449ac8f51))
* **mac:** the Mirror display list never reuses an answer from before the change ([fbde652](https://github.com/raiseCatError/meowdisplay/commit/fbde652d52abedd5e9c936c7098ae9e39714ef96))
* **android:** video frames and audio packets no longer go to the main thread ([7b89229](https://github.com/raiseCatError/meowdisplay/commit/7b89229856985887d1f3162015219e91cc466ee0))
* **window-mode:** warm the video encoder at launch (first start waited ~3 s for it); a Full Desktop pane is no longer restarted as stalled before its stream starts ([fd0212d](https://github.com/raiseCatError/meowdisplay/commit/fd0212dc4145d316f8298cc5478b5a79dd8292cf))

## [1.20.0](https://github.com/raiseCatError/meowdisplay/releases/tag/v1.20.0) (2026-10-25)

The first MeowDisplay release, built from OpenDisplay 1.19.0. Release notes: the
[v1.20.0 GitHub Release](https://github.com/raiseCatError/meowdisplay/releases/tag/v1.20.0).
Entries below this one are upstream OpenDisplay's.

## [1.19.0](https://github.com/peetzweg/opendisplay/compare/v1.18.0...v1.19.0) (2026-09-01)


### Features

* **mac:** full-pixel mirror capture and a receiver decode ceiling ([#258](https://github.com/peetzweg/opendisplay/issues/258)) ([f1f3ec5](https://github.com/peetzweg/opendisplay/commit/f1f3ec57540cb42325fc57d0f79b6a8d740744a5))

## [1.18.0](https://github.com/peetzweg/opendisplay/compare/v1.17.0...v1.18.0) (2026-09-01)


### Features

* **mac:** standalone OpenDisplay Receiver app, a spare Mac as a display ([#145](https://github.com/peetzweg/opendisplay/issues/145)) ([23b62b3](https://github.com/peetzweg/opendisplay/commit/23b62b3da59fbb3ce2836a29aec34c7f7bf71a1d))
* **web:** add coverage showcase ([#239](https://github.com/peetzweg/opendisplay/issues/239)) ([89d9902](https://github.com/peetzweg/opendisplay/commit/89d9902857e23c67c77b7e845ddbd7b8e99d4aea))

## [1.17.0](https://github.com/peetzweg/opendisplay/compare/v1.16.1...v1.17.0) (2026-08-20)


### Features

* **ios:** share the phone's connection log from Settings & Help ([#227](https://github.com/peetzweg/opendisplay/issues/227)) ([ba2ddb2](https://github.com/peetzweg/opendisplay/commit/ba2ddb2ceae30577a1d872f12425aa18a1cd3bde))


### Bug Fixes

* Honor the system capture stop and survive poisoned display identities ([#231](https://github.com/peetzweg/opendisplay/issues/231)) ([87b000b](https://github.com/peetzweg/opendisplay/commit/87b000b9906587d793c642e0dcd1b1032069f2e8))

## [1.16.1](https://github.com/peetzweg/opendisplay/compare/v1.16.0...v1.16.1) (2026-08-10)


### Bug Fixes

* Prevent Mac & iOS device displays from diverging due to dropped frames ([#207](https://github.com/peetzweg/opendisplay/issues/207)) ([c8b2417](https://github.com/peetzweg/opendisplay/commit/c8b24177cbab6df58bfc727873261c53a412cb89))

## [1.16.0](https://github.com/peetzweg/opendisplay/compare/v1.15.0...v1.16.0) (2026-08-08)


### Features

* **web:** add compatible apps section to the landing page ([#200](https://github.com/peetzweg/opendisplay/issues/200)) ([3d68908](https://github.com/peetzweg/opendisplay/commit/3d68908808d9b8bfe97a0bad3e1ce0e7e61f43df))


### Bug Fixes

* **mac:** fall back to a nil encoderSpecification when creation fails ([#197](https://github.com/peetzweg/opendisplay/issues/197)) ([#202](https://github.com/peetzweg/opendisplay/issues/202)) ([d9eb302](https://github.com/peetzweg/opendisplay/commit/d9eb302d4d25e2c72847420d5e462ff035520e49))
* **mac:** log rejected encodes instead of dropping them silently ([#118](https://github.com/peetzweg/opendisplay/issues/118)) ([215100d](https://github.com/peetzweg/opendisplay/commit/215100d09477712f75cfd6684a13cc6a68d0edc8))
* **mac:** preserve virtual displays across rotation ([#210](https://github.com/peetzweg/opendisplay/issues/210)) ([2a4abf7](https://github.com/peetzweg/opendisplay/commit/2a4abf7408866dec05e8461cf7086e8059cda877)), closes [#203](https://github.com/peetzweg/opendisplay/issues/203)
* **mac:** re-attach capture on stream death instead of full display rebuild ([#29](https://github.com/peetzweg/opendisplay/issues/29)) ([#157](https://github.com/peetzweg/opendisplay/issues/157)) ([ceebb2d](https://github.com/peetzweg/opendisplay/commit/ceebb2d46130c8aac912439279d7b1f71c851e31))

## [1.15.0](https://github.com/peetzweg/opendisplay/compare/v1.14.0...v1.15.0) (2026-08-02)


### Features

* **ios:** Apple Pencil input with pressure, tilt and proximity ([#163](https://github.com/peetzweg/opendisplay/issues/163)) ([1c857a4](https://github.com/peetzweg/opendisplay/commit/1c857a4ebd26080aedeba3086b7bee02a0a5a6c1))


### Bug Fixes

* **input:** stop two-finger scroll from firing a click ([#188](https://github.com/peetzweg/opendisplay/issues/188)) ([04590ed](https://github.com/peetzweg/opendisplay/commit/04590ed1871f533108d8a81f498df188c69f249c))
* **mac:** bound the log, throttle hot log paths, make it easy to send ([#180](https://github.com/peetzweg/opendisplay/issues/180)) ([19481a6](https://github.com/peetzweg/opendisplay/commit/19481a66aa7015eaf3830737bfb3cf43f105250d))

## [1.14.0](https://github.com/peetzweg/opendisplay/compare/v1.13.0...v1.14.0) (2026-07-30)


### Features

* **ios:** lower deployment target to iOS 16 ([#178](https://github.com/peetzweg/opendisplay/issues/178)) ([518b62d](https://github.com/peetzweg/opendisplay/commit/518b62d656a154f128f3e8bc677a9ad39004b7e5))

## [1.13.0](https://github.com/peetzweg/opendisplay/compare/v1.12.1...v1.13.0) (2026-07-21)


### Features

* end the session when the receiver sleeps, reconnect on wake ([#166](https://github.com/peetzweg/opendisplay/issues/166)) ([e7eb0e5](https://github.com/peetzweg/opendisplay/commit/e7eb0e57ede6bab10a31968dc66428cc266f9f9e))

## [1.12.1](https://github.com/peetzweg/opendisplay/compare/v1.12.0...v1.12.1) (2026-07-21)


### Performance Improvements

* reduce lag spikes when scrolling or drawing fast ([#162](https://github.com/peetzweg/opendisplay/issues/162)) ([0490441](https://github.com/peetzweg/opendisplay/commit/0490441cf147fe8c5f7d13e2f17333aae7544047))

## [1.12.0](https://github.com/peetzweg/opendisplay/compare/v0.11.0...v1.12.0) (2026-07-12)


### Features

* **ios:** add remote-config force-update gate ([#135](https://github.com/peetzweg/opendisplay/issues/135)) ([b4133f2](https://github.com/peetzweg/opendisplay/commit/b4133f25e27c6f8937b4cbf4b3985b82265068f7))
* **mac:** seamless transport switching between USB and WiFi ([8fecc3c](https://github.com/peetzweg/opendisplay/commit/8fecc3c4147da4778ce0111c55eb1aecd6bde22a))
* **protocol:** add version handshake on the wire ([#132](https://github.com/peetzweg/opendisplay/issues/132)) ([d506e6c](https://github.com/peetzweg/opendisplay/commit/d506e6cfc9c8ac43b5e56093ea5665df9426d86b))
* **web:** add four community posts to demo showcase ([3f13f9c](https://github.com/peetzweg/opendisplay/commit/3f13f9c0ef71fe666fadd46b48fe14887cba42c1))
* **web:** add Ko-fi support nudge banner under downloads ([10bfcdc](https://github.com/peetzweg/opendisplay/commit/10bfcdcceda08d6a948f14fed7e070cee717aba0))
* **web:** center hero Ko-fi nudge, move second to end of demo section ([d2256d4](https://github.com/peetzweg/opendisplay/commit/d2256d43e48292a4d4dd5297a8ece1b035430fdf))
* **web:** drop side borders on mobile Ko-fi nudge, keep top/bottom band ([2dd6b26](https://github.com/peetzweg/opendisplay/commit/2dd6b267514333394ffb4c8d54b0aa79ed17bc61))
* **web:** extract Ko-fi nudge into repeatable borderless SupportNudge section ([b12e00b](https://github.com/peetzweg/opendisplay/commit/b12e00b6202a5ec13995b5d9c278ce3f8db029e8))
* **web:** move Ko-fi nudge above downloads, drop hero support hint ([ca37938](https://github.com/peetzweg/opendisplay/commit/ca37938dc05767ffafd388dd223dab8a17ddd855))
* **web:** place sticky Ko-fi bar between hero and downloads section ([7c0f1e7](https://github.com/peetzweg/opendisplay/commit/7c0f1e776a41ef938a422e7c962dc9e5ee6a685a))
* **web:** revert Ko-fi nudge to centered bordered pill (drop full-width bar) ([a3e2b1d](https://github.com/peetzweg/opendisplay/commit/a3e2b1d1a12a9de5db57ea21485bf70341e6f111))
* **web:** show Ko-fi nudge both above (left) and below (centered) downloads ([66c1923](https://github.com/peetzweg/opendisplay/commit/66c192395f83e4c887fbbdc9d3870b5bd9a0ec91))
* **web:** single full-width sticky Ko-fi bar above downloads; unsticks at support; pointer cursor on support button ([2523672](https://github.com/peetzweg/opendisplay/commit/25236724858b49eac37b066571258f9fc449b6d2))
* **web:** sticky Ko-fi support nudge between hero and downloads ([15a18e7](https://github.com/peetzweg/opendisplay/commit/15a18e771303648563e968b2778895ac361fdc03))


### Bug Fixes

* **mac:** cancel virtual display retry on disconnect ([a131076](https://github.com/peetzweg/opendisplay/commit/a131076892780d0a9dcdc12aa9047d1240598999))
* **mac:** generation-guard the reconnect dial ([79452c7](https://github.com/peetzweg/opendisplay/commit/79452c7bef3e9b356d5e72b7401a8d4d9025cad2))
* **mac:** latest arrangement wins across orientation flips ([ad7800d](https://github.com/peetzweg/opendisplay/commit/ad7800dcb12a4557bd07a8481f7913da3b762fdd))
* **mac:** remember virtual display arrangement across reconnects ([72d4578](https://github.com/peetzweg/opendisplay/commit/72d45781c05ce9cf43e38476460e3b32977e17b6)), closes [#116](https://github.com/peetzweg/opendisplay/issues/116)
* **mac:** retry virtual display creation while a stale serial lingers ([8acc36c](https://github.com/peetzweg/opendisplay/commit/8acc36c3690351cd74541e0cf583c80c578435ef))


### Miscellaneous Chores

* release 1.12.0 ([5dc7b31](https://github.com/peetzweg/opendisplay/commit/5dc7b31ed6b3d6c19a4bebabe7e8ffa1981eafc4))

## [0.11.0](https://github.com/peetzweg/opendisplay/compare/v0.10.1...v0.11.0) (2026-07-07)


### Features

* **web:** full-bleed showcase strip with ad-blocker-proof tweet fallbacks ([26879c2](https://github.com/peetzweg/opendisplay/commit/26879c28f7c2912e8fc86b7c24ea3de7c58ac3d1))
* **web:** replace live X embeds with self-hosted static post cards ([9415b37](https://github.com/peetzweg/opendisplay/commit/9415b37ba2639ced50707b52efae921f5b2d84d2))
* **web:** showcase community tweets alongside the demo video ([9d95a94](https://github.com/peetzweg/opendisplay/commit/9d95a94cb56dcb4b99b630204610576cc4e8ec47))
* **web:** showcase community tweets alongside the demo video ([b32a4d1](https://github.com/peetzweg/opendisplay/commit/b32a4d1f2327e7d06166f4892acd6d70a70137dd))


### Bug Fixes

* **mac:** force extend-mode virtual display out of system mirror sets ([84f7dee](https://github.com/peetzweg/opendisplay/commit/84f7dee8e22f80c7b7a5d1e3bc23cb933fa56817))
* **mac:** force extend-mode virtual display out of system mirror sets ([#100](https://github.com/peetzweg/opendisplay/issues/100)) ([e3fca0e](https://github.com/peetzweg/opendisplay/commit/e3fca0e0869faafe9af9e3bd617ed9e8c936b64a))

## [0.10.1](https://github.com/peetzweg/opendisplay/compare/v0.10.0...v0.10.1) (2026-07-03)


### Bug Fixes

* **ci:** appcast never publishes on first release (untracked file) ([090144c](https://github.com/peetzweg/opendisplay/commit/090144cd195acf2397d804ddf5e5538ed7ece1ac))
* **ci:** publish appcast on first release (detect untracked file) ([db16008](https://github.com/peetzweg/opendisplay/commit/db16008ef3c9176b33ba3b8c319cc843547155c1))

## [0.10.0](https://github.com/peetzweg/opendisplay/compare/v0.9.0...v0.10.0) (2026-07-03)


### Features

* **mac:** scaffold Sparkle auto-update with Pages-hosted appcast ([42415f8](https://github.com/peetzweg/opendisplay/commit/42415f802485136b7bf4261705aae47863430787))
* **mac:** Sparkle auto-update with Pages-hosted appcast (rebase of [#70](https://github.com/peetzweg/opendisplay/issues/70)) ([1d52c29](https://github.com/peetzweg/opendisplay/commit/1d52c298cb3ed125e340fd6d9f115521a2404370))
* **web:** activate App Store download link for iOS receiver ([9ae421e](https://github.com/peetzweg/opendisplay/commit/9ae421ee079b558bb1ad095dab35a007eabb1b5b))
* **web:** add demo video section ([6a5a358](https://github.com/peetzweg/opendisplay/commit/6a5a358730e7844f528dcb9fcabf2b14a36c6e01))
* **web:** add hero app-icon logo with animated navbar handoff ([c4b2997](https://github.com/peetzweg/opendisplay/commit/c4b29971778905c1e29606a7d51f63c3d281f3e7))
* **web:** add multi-screen feature, tweak Ko-fi iPad wording ([279a39d](https://github.com/peetzweg/opendisplay/commit/279a39dd12dc58b6dbff9f78c9c8ac234fd40e37))
* **web:** add Plausible analytics and iOS Smart App Banner ([5504d91](https://github.com/peetzweg/opendisplay/commit/5504d91d46fbd6f4d41e964df5733eea9855eab5))
* **web:** add social share image and FAQPage structured data ([3fe0915](https://github.com/peetzweg/opendisplay/commit/3fe0915d25381a3f3276d61d88e4df5e463dc97c))
* **web:** align download secondary links, add older-version link, iPadOS, mobile step order ([1d59277](https://github.com/peetzweg/opendisplay/commit/1d59277bc1402f609a47d5fa184c93ee5351f34c))
* **web:** refine feature copy and reorder the grid ([a4e0799](https://github.com/peetzweg/opendisplay/commit/a4e0799a4ce6e2bb3ddd896e8113e1136f6df03f))
* **web:** reorder sections, Ko-fi branding, cost transparency, scroll-spy ([36105d3](https://github.com/peetzweg/opendisplay/commit/36105d3b1624f869ba7ce2fea29227281ceb7468))
* **web:** serve site from opendisplay.app custom domain ([712918f](https://github.com/peetzweg/opendisplay/commit/712918f21ca03c9a457a75766165896b2f7c99a2))


### Bug Fixes

* **ci:** guard Sparkle appcast step via env, not secrets context ([acd23b5](https://github.com/peetzweg/opendisplay/commit/acd23b5ca0fb087908494ada816cb3cb16ecf197))
* **ci:** release workflow fails at startup (secrets in if:) ([ff2e82f](https://github.com/peetzweg/opendisplay/commit/ff2e82f31f96973aee70674f648d56b4c47c2788))

## [0.9.0](https://github.com/peetzweg/opendisplay/compare/v0.8.0...v0.9.0) (2026-06-30)


### Features

* rename app to OpenDisplay ([07d9962](https://github.com/peetzweg/opendisplay/commit/07d9962ef83ffab8628a263f978e98d5f1cd1d94))

## [0.8.0](https://github.com/peetzweg/opensidecar/compare/v0.7.2...v0.8.0) (2026-06-29)


### Features

* **site:** improve landing-page SEO (robots, sitemap, meta) ([757983c](https://github.com/peetzweg/opensidecar/commit/757983c33d2d310dd9b32749b3cf8827d8b99eeb))
* **site:** improve landing-page SEO (robots, sitemap, meta) ([d1e63c9](https://github.com/peetzweg/opensidecar/commit/d1e63c902fcdbf462b49e1eef441087b459cab05)), closes [#59](https://github.com/peetzweg/opensidecar/issues/59)


### Bug Fixes

* **mac:** guard liveness monitors against double-start ([#75](https://github.com/peetzweg/opensidecar/issues/75) hardening) ([0c96e65](https://github.com/peetzweg/opensidecar/commit/0c96e65f75d6de1de980dc9b80fc7a57728e5da0))
* **mac:** stop CPU leak that creeps up across sleep/wake ([#75](https://github.com/peetzweg/opensidecar/issues/75)) ([c365668](https://github.com/peetzweg/opensidecar/commit/c365668e1a45e9dfbde44b1256ea9b4982270638))
* **mac:** stop cursor-image poll leak across sleep/wake ([#75](https://github.com/peetzweg/opensidecar/issues/75)) ([0e8a959](https://github.com/peetzweg/opensidecar/commit/0e8a9591cc6e2d73507c355ce84178344b0fcfae))

## [0.7.2](https://github.com/peetzweg/opensidecar/compare/v0.7.1...v0.7.2) (2026-06-23)


### Bug Fixes

* cd the DMG shell block to the repo root instead of expanding paths ([557bbf9](https://github.com/peetzweg/opensidecar/commit/557bbf9f5d7f9d75cd32b763a3c1347a843d6fa5))

## [0.7.1](https://github.com/peetzweg/opensidecar/compare/v0.7.0...v0.7.1) (2026-06-23)


### Bug Fixes

* use absolute paths when packaging the macOS DMG ([04860c7](https://github.com/peetzweg/opensidecar/commit/04860c7cf3549cbfb5b2e881cd017a3493df8c6e))

## [0.7.0](https://github.com/peetzweg/opensidecar/compare/v0.6.16...v0.7.0) (2026-06-23)


### Features

* **iOS:** first-run onboarding hint that the Mac app is required ([3d012f3](https://github.com/peetzweg/opensidecar/commit/3d012f30024f946b04064716f143bdf60762820a)), closes [#49](https://github.com/peetzweg/opensidecar/issues/49)
* new app icon + branding (laptop + display, happy-Mac faces) ([65dabce](https://github.com/peetzweg/opensidecar/commit/65dabce97541a0c470f5eadd3942e09eae664190))
* ship notarized .dmg + wire TestFlight link ([#48](https://github.com/peetzweg/opensidecar/issues/48)) ([1c10ce9](https://github.com/peetzweg/opensidecar/commit/1c10ce964a62180a4aea427ecf8965ab706b9045))
* ship notarized .dmg, wire TestFlight link ([#48](https://github.com/peetzweg/opensidecar/issues/48)) ([e902f14](https://github.com/peetzweg/opensidecar/commit/e902f14f30404f0b84600bb307591c7c6491af70))


### Bug Fixes

* **docs:** restore horizontal padding on mobile for hero and table ([7b10044](https://github.com/peetzweg/opensidecar/commit/7b100441433b94680972fd8e2473e66ddb36240e))

## [0.6.16](https://github.com/peetzweg/opensidecar/compare/v0.6.15...v0.6.16) (2026-06-15)


### Bug Fixes

* inject release version and unique build number into app builds ([924b464](https://github.com/peetzweg/opensidecar/commit/924b464f43d1170808b77e48448b6e2ecdd61ab4))

## [0.6.15](https://github.com/peetzweg/opensidecar/compare/v0.6.14...v0.6.15) (2026-06-15)


### Bug Fixes

* use full explicit iOS app icon set for TestFlight validation ([42569e3](https://github.com/peetzweg/opensidecar/commit/42569e381538eceaf8c8c070332b4939788d0338))

## [0.6.14](https://github.com/peetzweg/opensidecar/compare/v0.6.13...v0.6.14) (2026-06-15)


### Bug Fixes

* add CFBundleIcons with both IconName and IconFiles to resolve 90022/90023 ([271bd7a](https://github.com/peetzweg/opensidecar/commit/271bd7a5edf4277730dc3da4cc7f73c3f9398848))
* move legacy icons to iOS/ root, drop CFBundleIcons ([10e5b51](https://github.com/peetzweg/opensidecar/commit/10e5b51a1d313f8b43ff49efe4ed5f7e5f42ef3a))

## [0.6.13](https://github.com/peetzweg/opensidecar/compare/v0.6.12...v0.6.13) (2026-06-15)


### Bug Fixes

* add standalone legacy icon PNGs to fix altool 90022/90023/90713 ([783ecdd](https://github.com/peetzweg/opensidecar/commit/783ecddc5c214e8b385399159b935262af0fbb6f))

## [0.6.12](https://github.com/peetzweg/opensidecar/compare/v0.6.11...v0.6.12) (2026-06-15)


### Bug Fixes

* try universal/ios without size or rendering-intent ([d3fa276](https://github.com/peetzweg/opensidecar/commit/d3fa2769ee607b3c6803810aa549c769803b5778))

## [0.6.11](https://github.com/peetzweg/opensidecar/compare/v0.6.10...v0.6.11) (2026-06-15)


### Bug Fixes

* combined icon format with rendering-intent + CFBundleIconName ([9b606c1](https://github.com/peetzweg/opensidecar/commit/9b606c1646626cac1d48bd6b73344281cbb7e63f))

## [0.6.10](https://github.com/peetzweg/opensidecar/compare/v0.6.9...v0.6.10) (2026-06-15)


### Bug Fixes

* use Xcode 26 icon format with rendering-intent template ([1169c57](https://github.com/peetzweg/opensidecar/commit/1169c57c4ec1b84bae0ae73ea6bae96f00cb6358))

## [0.6.9](https://github.com/peetzweg/opensidecar/compare/v0.6.8...v0.6.9) (2026-06-15)


### Bug Fixes

* add universal ios-marketing icon alongside per-size entries ([0075d95](https://github.com/peetzweg/opensidecar/commit/0075d95ba31c8286106e106a0591fc48ecbc6dd8))

## [0.6.8](https://github.com/peetzweg/opensidecar/compare/v0.6.7...v0.6.8) (2026-06-15)


### Bug Fixes

* use Xcode 16+ universal app icon format for iOS ([fdcf118](https://github.com/peetzweg/opensidecar/commit/fdcf11894f4962d288fd54e1a6b3c16c8a551e5a))

## [0.6.7](https://github.com/peetzweg/opensidecar/compare/v0.6.6...v0.6.7) (2026-06-15)


### Bug Fixes

* add iPad icon sizes and switch CI to macos-26 for iOS 26 SDK ([2e0ad58](https://github.com/peetzweg/opensidecar/commit/2e0ad589ee80c039fb6fed7c18b286d67336e599))

## [0.6.6](https://github.com/peetzweg/opensidecar/compare/v0.6.5...v0.6.6) (2026-06-15)


### Bug Fixes

* pass explicit app_identifier to upload_to_testflight ([8bd61c4](https://github.com/peetzweg/opensidecar/commit/8bd61c4dad87333a8db276e48672f51db4d0bf64))

## [0.6.5](https://github.com/peetzweg/opensidecar/compare/v0.6.4...v0.6.5) (2026-06-15)


### Bug Fixes

* add setup_ci for keychain and correct Mac profile name ([c29944c](https://github.com/peetzweg/opensidecar/commit/c29944c3073967418801eb63c1656d441922612c))

## [0.6.4](https://github.com/peetzweg/opensidecar/compare/v0.6.3...v0.6.4) (2026-06-14)


### Bug Fixes

* wire match profiles to xcodebuild via update_code_signing_settings ([ea0fcdd](https://github.com/peetzweg/opensidecar/commit/ea0fcddad566170d892391287dc1c83d349d5b71))

## [0.6.3](https://github.com/peetzweg/opensidecar/compare/v0.6.2...v0.6.3) (2026-06-14)


### Bug Fixes

* use manual code signing for iOS Release to work with match ([200f665](https://github.com/peetzweg/opensidecar/commit/200f66571f159aff875543cbf87db3f5ffbc0752))

## [0.6.2](https://github.com/peetzweg/opensidecar/compare/v0.6.1...v0.6.2) (2026-06-14)


### Bug Fixes

* add explicit schemes to project.yml and restore SSH deploy key workflow ([9262883](https://github.com/peetzweg/opensidecar/commit/9262883fb656062054887479fa9fee7496dec1cd))

## [0.6.1](https://github.com/peetzweg/opensidecar/compare/v0.6.0...v0.6.1) (2026-06-14)


### Bug Fixes

* trigger release build with split CI jobs ([99100a6](https://github.com/peetzweg/opensidecar/commit/99100a6087d41db461bf45b674f84f60a94ddb81))

## [0.6.0](https://github.com/peetzweg/opensidecar/compare/v0.5.0...v0.6.0) (2026-06-14)


### Features

* fastlane release pipeline for iOS TestFlight and notarized Mac builds ([d940685](https://github.com/peetzweg/opensidecar/commit/d940685d9a515a0f11fe248c1f85e95e67a8d39d))

## [0.5.0](https://github.com/peetzweg/opensidecar/compare/v0.4.0...v0.5.0) (2026-06-11)


### Features

* auto-connect the -host/-port manual endpoint alongside devices ([e3dfc0f](https://github.com/peetzweg/opensidecar/commit/e3dfc0f7db6de8a1aaa39c4afedd6d2db4df9830))
* dedupe USB/WiFi sessions to the same physical device ([3228256](https://github.com/peetzweg/opensidecar/commit/3228256139ab80e658c7f0d019b30f91346ee854))
* multi-device sessions — one virtual display per connected device ([272a794](https://github.com/peetzweg/opensidecar/commit/272a794d20946dd8133cdb673104c589ed87c81b))
* multiple devices as simultaneous extended displays ([bc6b869](https://github.com/peetzweg/opensidecar/commit/bc6b869a321a964656d9c30c249c558c1afe8d99))
* one row per physical device, no automatic transport handover ([1cf5745](https://github.com/peetzweg/opensidecar/commit/1cf57450a09c632388fbb4f833f701e8aed89c54))
* per-display test patterns + multi-device docs and test tool ([d04a4ce](https://github.com/peetzweg/opensidecar/commit/d04a4cec233a061d1b6ef0d9fb12b27094b35cc5))
* relicense from MIT to GPL-3.0 ([22607a7](https://github.com/peetzweg/opensidecar/commit/22607a760afe0589f1f2485743b0a972b5f71804))


### Bug Fixes

* enforce HiDPI mode continuously, orientation-specific display serials ([300330e](https://github.com/peetzweg/opensidecar/commit/300330ea05d8ab0b99d9a3822bf745b33a2d28a7))
* real event source + clickState on injected clicks ([ede0ce4](https://github.com/peetzweg/opensidecar/commit/ede0ce4c11a0da2385109222338398216676d248))
* size the cursor sprite against the live display mode ([b494081](https://github.com/peetzweg/opensidecar/commit/b49408116d320655e2a13d0dbec5b45d220fb64a))
* user clicks take over dying sessions; recover vanished [@2x](https://github.com/2x) modes ([0b74810](https://github.com/peetzweg/opensidecar/commit/0b74810acf013116e8343bcebea422da661f262d))

## [0.4.0](https://github.com/peetzweg/opensidecar/compare/v0.3.0...v0.4.0) (2026-06-11)


### Features

* built-in USB connectivity (drop the iproxy requirement) ([3ab674a](https://github.com/peetzweg/opensidecar/commit/3ab674acc15f271dd36d3001abee927aff762c41))
* built-in USB connectivity over usbmuxd, drop the iproxy requirement ([79e07a5](https://github.com/peetzweg/opensidecar/commit/79e07a5bf011ad341a45c3f0de4fb7eac3002463))
* editable device name for the WiFi connection picker ([eb6f036](https://github.com/peetzweg/opensidecar/commit/eb6f036f062954cdd43f0159763e50431a692de1))
* editable device name for the WiFi picker ([a470abc](https://github.com/peetzweg/opensidecar/commit/a470abc74a18b84194507669b645423f76c5b6f9))


### Bug Fixes

* cursor disappears after a reconnect ([288e3b1](https://github.com/peetzweg/opensidecar/commit/288e3b10b1e0538034e39715f99a869036d6b51e))
* device-name field needed two taps to edit ([0855813](https://github.com/peetzweg/opensidecar/commit/0855813fafb457f04cec8710617c0de9ef24dc91))
* re-send the cursor sprite to a reconnecting receiver ([2c13082](https://github.com/peetzweg/opensidecar/commit/2c130820deb94cebadada633a08c934e16d5c7db))
* wrap the performance overlay so it fits in portrait ([809368c](https://github.com/peetzweg/opensidecar/commit/809368cc8bdff47e6c59a732aac8df59f9431ba5))

## [0.3.0](https://github.com/peetzweg/opensidecar/compare/v0.2.0...v0.3.0) (2026-06-10)


### Features

* app presentation modes and menu bar panel sizing fix ([cc7caa5](https://github.com/peetzweg/opensidecar/commit/cc7caa593b99c1f2cecc2eb5e5fa55ecc6fd6fbe))
* end session when the device disconnects, rename Phone target to iOS ([5b99719](https://github.com/peetzweg/opensidecar/commit/5b99719cb5a630b3bfc103aca5844d4e82513456))
* experimental Metal renderer with true glass-time latency metric ([e9b784c](https://github.com/peetzweg/opensidecar/commit/e9b784c6b444c86b6527889827db0cd111d9e7f4))
* local cursor echo — pointer rendered on-device off the video path ([f043be5](https://github.com/peetzweg/opensidecar/commit/f043be5da9263fa3e5e86ca4f8d9b3759eee8f6e))
* menu bar app, true latency telemetry, quality presets, low-latency encoder ([d826668](https://github.com/peetzweg/opensidecar/commit/d826668f189078287682148744eeb341a50e32c0))
* transport badge and expanded debug overlay, Release deployment ([547355d](https://github.com/peetzweg/opensidecar/commit/547355d51f55c7eeaa07ffce4a7e336e6159617f))


### Bug Fixes

* Metal renderer A/B verdict — system layer wins, Metal stays opt-in ([49b4b8d](https://github.com/peetzweg/opensidecar/commit/49b4b8d83d59d780fb5059575dd8c13ab7afd041))
* rebuild the capture pipeline when the stream dies ([bc0f9d8](https://github.com/peetzweg/opensidecar/commit/bc0f9d8416d1fa301ed5e6859978738af64f06bb))


### Performance Improvements

* sustain true 60fps capture and cut input latency ([964d567](https://github.com/peetzweg/opensidecar/commit/964d5678e891055ea126b2ffa10fba97ade6a283))

## [0.2.0](https://github.com/peetzweg/opensidecar/compare/v0.1.0...v0.2.0) (2026-06-10)


### Features

* Arrange Displays shortcut in the Mac app ([c64bdec](https://github.com/peetzweg/opensidecar/commit/c64bdec442499408811ff64badaaae5954e129d5))
* opt-in performance overlay on the iPhone ([770b5d1](https://github.com/peetzweg/opensidecar/commit/770b5d1609aeda27e082e01cf7c5ee1dcf0df82f))
* permission status UI, iOS settings screen, system light/dark mode ([f5a4131](https://github.com/peetzweg/opensidecar/commit/f5a41311ed8bc2cd749f6168b37d8ed5339ff7f9))
* rebrand to a neutral Apple white-and-blue palette ([d2543a0](https://github.com/peetzweg/opensidecar/commit/d2543a067afd3ae286b451b95672200d5e47b3ef))


### Bug Fixes

* automatic recovery from stale and half-open connections ([8b49ccb](https://github.com/peetzweg/opensidecar/commit/8b49ccb540ee4e335d486472d470857dd8324808))

## 0.1.0 (2026-06-10)


### Features

* automated releases with downloadable macOS and iOS builds ([377b5d3](https://github.com/peetzweg/opensidecar/commit/377b5d3621b8cf826cc7f74ff3fdc23607577d08))
