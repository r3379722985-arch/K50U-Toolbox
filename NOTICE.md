# 第三方素材声明 · NOTICE

本模块（`apple_k50u_toolbox`）的**代码**以 MIT 许可开源，可以自由修改、二次分发。

但模块内打包的下列**素材**不属于 MIT 许可范围：

| 路径 | 内容 | 版权 |
| --- | --- | --- |
| `system/product/media/bootanimation.zip` | 白苹果 + 进度条开机动画（1220×2712 @60fps） | Apple Inc. 视觉风格，二次制作 |
| `system/product/media/audio/ui/*.ogg` | 18 组 iOS 系统音效 | Apple Inc. |
| `audio_pack/*.ogg` | 同上，音效源文件 | Apple Inc. |
| `webroot/preview/*.ogg` | 同上，WebUI 试听用 | Apple Inc. |

## 使用限制

- **仅供个人设备美化使用**。
- **请勿商用**（包括但不限于打包售卖、付费渠道分发、随硬件预装）。
- **请勿单独分发**上述素材文件本身。
- 如你是权利人并认为此处使用不当，请提 Issue，我会在 72 小时内移除相关文件。

## 为什么还放在仓库里

因为这个模块的卖点之一就是"开机一瞬间的果味"，拆掉素材后模块对使用者没意义。
如果你只想用功能部分，删掉 `audio_pack/`、`webroot/preview/` 和
`system/product/media/` 三个目录，其余功能完全不受影响。

## 我的二次创作部分

以下内容为本人原创或整合，属 MIT 范围：

- `scripts/toolbox.sh`、`scripts/charge_lib.sh`、`service.sh` 的全部控充与调优逻辑
- `webroot/index.html` 毛玻璃 WebUI（单文件、无外部依赖）
- `assets/hosts_adblock` 规则筛选与合并
- `system/product/etc/sysconfig/google.xml` 配置项整理
