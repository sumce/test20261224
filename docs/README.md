# 月亮的另一面

一支 85 秒的非官方 OpenAI 介绍短片。从「月亮为什么会变弯？」讲起，看看 ChatGPT 如何解释月相、用图像呈现想象，以及 Codex 如何把想法变成能亲手操作的月相模拟器。

![月亮的另一面电影海报](poster.png)

### 直接下载

- [轻量版 MP4，720p，约 8 MB](https://github.com/sumce/test20261224/raw/refs/heads/main/docs/preview.mp4)
- [原片 MP4，1080p，48 帧，约 58 MB](https://github.com/sumce/test20261224/raw/refs/heads/main/docs/OpenAI.mp4)
- [独立月相模拟器](https://github.com/sumce/test20261224/raw/refs/heads/main/docs/Moon.html) · 下载后用浏览器打开，支持拖动月面、滑动时间轴和自动播放。
- [高清海报](https://github.com/sumce/test20261224/raw/refs/heads/main/docs/poster.png)

### 播放和配乐

两个视频都没有音轨。打开首页后，点「为短片配乐」，选取自己有权使用的音频。浏览器会先将完整音频压缩为 M4A，再自动合成有声 MP4。两份文件可分别保存。音频只在本机处理，原文件保持不变。M4A 默认采用 192 kb/s AAC，较长的录音会自动降低目标码率，尽量控制在 30 MiB 以内。使用「完整音频」时，画面速度随音频时长调整。使用「85 秒短片」时，可以选择音乐起点。建议在电脑上使用新版 Chrome 或 Edge。

也可以下载本目录，在本目录内运行 `python3 -m http.server 8080 --bind 127.0.0.1`，然后打开 [本地首页](http://127.0.0.1:8080/)。配乐工具需要通过 HTTP 或 HTTPS 读取同目录的视频。

### 资料来源

- [OpenAI 的使命](https://openai.com/about/) · [ChatGPT](https://openai.com/index/chatgpt/) · [Codex](https://openai.com/index/introducing-codex/)
- 月表影像与高程数据来自 [NASA 科学可视化工作室的 CGI Moon Kit](https://svs.gsfc.nasa.gov/4720/)，Ernie Wright，LRO 任务 LROC 与 LOLA 仪器。模拟器按平均朔望月演示，不对应具体日期。
- 配乐工具使用 Mediabunny 和 FFmpeg AAC 编码器。许可说明见配乐页面底部。
