## Maple v1.1.9 更新日志

- **统一视图布局指标（`ViewLayoutMetrics`）**：抽取列表、图标、画廊与分栏四大视图的共享设计 Token，统一缩略图尺寸范围、行高与间距计算规范。
- **Mac App Store 沙盒适配支持**：
  - 新增 `SandboxBookmarkManager` 安全作用域书签管理，支持沙盒环境下首次授权引导、目录权限持久化恢复及在「设置」中随时管理授权目录。
  - 通过 `#if APP_STORE` 条件编译隔离自更新、系统默认文件管理器切换与 Apple Events 相关逻辑，保留开源直发版完整功能。
- **隐私政策与发布流程完善**：新增中英双语隐私政策页面（`docs/privacy.html`），并修复 GitHub Actions 自动化构建与版本打包配置。
