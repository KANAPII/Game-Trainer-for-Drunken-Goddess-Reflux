# BCS Trainer

[English](README.md) | **简体中文**

**PUKEY_GODDESS_SHOT_TRICK**（酒鬼女神的酒诡）的外部修改器，由一个 UE4SS Lua mod 和一个独立小窗口组成。

<img width="586" height="753" alt="image" src="https://github.com/user-attachments/assets/9c8670ea-e1da-453e-b927-8539413f0bee" />

---

## 功能

- **金币** —— 读取与修改
- **蜡烛**（剩余生命）—— 修改，并显示上限
- **醉意** —— 修改己方与对手的当前值、上限
- **锁定** —— 把任意一项钉住，不再变化
- **台面度数** —— 读取并修改台面上每一杯的度数（左 → 右）
- **卡组管理** —— 查看持有卡组，添加 / 删除 / 复制（Ctrl / Shift 多选）

<img width="586" height="753" alt="image" src="https://github.com/user-attachments/assets/8c4e3856-53d1-4e2b-bff2-e5457d3a9ffc" />

---

## 环境要求
| [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS/releases) | v4.0.0 或更新 |
---

## 安装

### 1. 安装 UE4SS

从 **https://github.com/UE4SS-RE/RE-UE4SS/releases** 下载最新版。

解压到游戏的 **`Binaries\Win64`** 目录，也就是游戏 exe 旁边：

```
PUKEY_GODDESS_SHOT_TRICK\
└── PUKEY_GODDESS_SHOT_TRICK\
    └── Binaries\
        └── Win64\
            ├── PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe
            ├── dwmapi.dll          （UE4SS 提供）
            └── ue4ss\              （UE4SS 提供）
```

### 2. 安装本修改器

把 `BCS_Trainer` 整个文件夹放到：

```
...\Binaries\Win64\ue4ss\Mods\BCS_Trainer\
```

放好后结构如下：

```
...\Binaries\Win64\ue4ss\Mods\BCS_Trainer\
├── scripts\main.lua
└── UI\BCS_Trainer.exe

```

### 3. 启用 mod

打开 `...\Binaries\Win64\ue4ss\Mods\mods.txt`，加入（或确认已有）这一行：

```
BCS_Trainer : 1
```

### 4. 使用

1. 启动游戏；
2. 双击 `Mods\BCS_Trainer\UI\` 里的 `BCS_Trainer.exe`；
3. 等左上角状态变绿 —— 显示 `已连接 · 对局中` 就通了。

输入数字后按 **回车**（或点别处）即可生效。

---

## 注意事项

- 修改会**立即写入存档** —— 在意存档的话请先备份。
- 修改器与 mod 之间通过 `C:\Users\Public\BCS_Trainer\bridge\` 下的几个文本文件通信，该目录会自动创建。

---

