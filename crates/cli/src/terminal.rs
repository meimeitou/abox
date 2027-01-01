//! Line-oriented menu works over SSH, serial consoles and terminals without a TTY.
use crate::{
    client::{Address, Command as C, Device, Pair, Share, invoke, rpc},
    config::Config,
    management::Admin,
};
use anyhow::{Context, Result, ensure};
use serde_json::Value as V;
use std::{
    io::{self, IsTerminal, Write},
    path::Path,
};

fn text(v: &V) -> String {
    v.as_str().unwrap_or("—").escape_debug().to_string()
}
fn prefix(v: &V) -> &str {
    v.as_str().and_then(|id| id.get(..10)).unwrap_or("—")
}
fn on(v: &V) -> &'static str {
    if v == true { "开" } else { "关" }
}
fn bytes(v: &V) -> String {
    let n = v.as_u64().unwrap_or(0);
    if n >= 1 << 20 {
        format!("{:.1} MiB", n as f64 / 1048576.)
    } else {
        format!("{:.1} KiB", n as f64 / 1024.)
    }
}
fn list(v: &V) -> &[V] {
    v.as_array().map(Vec::as_slice).unwrap_or_default()
}
fn meter(v: &V) -> String {
    v.as_u64().map(|x| format!("{x}%")).unwrap_or("—".into())
}

pub fn render(cmd: &C, v: &V) -> bool {
    match cmd {
        C::Status => println!(
            "{} · {}   在线 {}   UDP {}   中继就绪 {}\n{}",
            text(&v["name"]),
            prefix(&v["id"]),
            v["connected"],
            v["port"],
            on(&v["relay_ready"]),
            text(&v["error"])
        ),
        C::Devices => {
            for p in list(v) {
                println!(
                    "{} · {}  {}  {}  {}  {}",
                    text(&p["name"]),
                    prefix(&p["id"]),
                    if p["connected"] == true {
                        "在线"
                    } else if p["trusted"] == true {
                        "离线"
                    } else {
                        "未配对"
                    },
                    text(&p["path"]),
                    text(&p["route"]["direction"]),
                    if p["manager"] == true {
                        "管理员"
                    } else {
                        ""
                    }
                );
            }
            if list(v).is_empty() {
                println!("未发现其他设备")
            }
        }
        C::Diagnose => {
            println!(
                "{}  ·  运行 {} 秒  ·  UDP {}\nCPU {}    内存 {}    磁盘 {}\n中继 {}   就绪 {}   自动接收 {}   暂停发送 {}",
                text(&v["name"]),
                v["uptime"],
                v["port"],
                meter(&v["cpu"]),
                meter(&v["memory"]),
                meter(&v["disk"]),
                text(&v["relayActive"]),
                on(&v["relayReady"]),
                on(&v["receive"]),
                on(&v["paused"])
            );
            for p in list(&v["devices"]) {
                println!(
                    "{} · {}   {}   {} ms",
                    text(&p["name"]),
                    prefix(&p["id"]),
                    text(&p["path"]),
                    p["rtt"]
                );
            }
        }
        C::Tasks => {
            if let Some(jobs) = v["outgoing"].as_object() {
                for (id, row) in jobs {
                    println!("队列  {}  {}", text(&row["name"]), id)
                }
            }
            for t in list(&v["transfers"]).iter().take(30) {
                println!(
                    "{} {}  {}  {} / {}   {}/s",
                    if t["incoming"] == true {
                        "接收"
                    } else {
                        "发送"
                    },
                    text(&t["name"]),
                    text(&t["status"]),
                    bytes(&t["done"]),
                    bytes(&t["size"]),
                    bytes(&t["bytes_per_sec"])
                );
            }
            println!("收件箱  {}", text(&v["inbox"]));
        }
        C::Logs => {
            for entry in list(v) {
                println!("{}", text(entry))
            }
        }
        C::Share(Share::List) => {
            for row in list(v) {
                println!(
                    "{}  {}  {}",
                    prefix(&row["peer"]),
                    text(&row["id"]),
                    text(&row["path"])
                )
            }
        }
        C::Ls { .. } => {
            for row in list(&v["rows"]) {
                println!(
                    "{} {}",
                    if row["dir"] == true || row["id"].is_string() {
                        "目录".into()
                    } else {
                        bytes(&row["size"])
                    },
                    text(&row["name"])
                )
            }
        }
        _ => return false,
    }
    true
}

fn prompt(label: &str) -> Result<String> {
    print!("{label} › ");
    io::stdout().flush()?;
    let mut line = String::new();
    ensure!(io::stdin().read_line(&mut line)? > 0, "输入已结束");
    Ok(line.trim().into())
}
fn required(label: &str) -> Result<String> {
    let answer = prompt(label)?;
    ensure!(!answer.is_empty(), "已取消");
    Ok(answer)
}
fn confirm(label: &str) -> Result<bool> {
    Ok(prompt(&format!("{label} [y/N]"))?.eq_ignore_ascii_case("y"))
}

fn choose(path: &Path, option: &str) -> Result<()> {
    let run = |cmd| invoke(path, cmd, false);
    let peer = || -> Result<String> {
        run(C::Devices)?;
        required("设备 ID 前缀")
    };
    match option {
        "1" => {
            let mode = prompt(
                "1 本机邀请   2 指定地址   3 中继邀请   4 粘贴邀请   5 核对配对码   0 返回",
            )?;
            match mode.as_str() {
                "0" => return Ok(()),
                "4" => {
                    println!("请粘贴完整邀请并回车");
                    run(C::Pair {
                        action: Some(Pair::Join {
                            invitation: String::new(),
                        }),
                        address: vec![],
                        relay: false,
                    })?;
                }
                "5" => {}
                "1" | "2" | "3" => run(C::Pair {
                    action: None,
                    address: if mode == "2" {
                        vec![required("主机:端口")?]
                    } else {
                        vec![]
                    },
                    relay: mode == "3",
                })?,
                _ => return Ok(()),
            }
            if mode != "5" {
                prompt("对端已连接后按回车核对")?;
            }
            let v = rpc(
                &Config::read(path)?,
                &C::Pair {
                    action: Some(Pair::Pending),
                    address: vec![],
                    relay: false,
                },
            )?;
            println!("设备 {}\n配对码 {}", text(&v["peer"]), text(&v["code"]));
            let action = if confirm("两端配对码一致，确认配对")? {
                Pair::Confirm {
                    peer: text(&v["peer"]),
                    code: text(&v["code"]),
                }
            } else {
                Pair::Cancel
            };
            run(C::Pair {
                action: Some(action),
                address: vec![],
                relay: false,
            })
        }
        "2" => {
            run(C::Devices)?;
            let act = prompt(
                "1 备注   2 授予管理   3 撤销管理   4 添加地址   5 移除设备   6 授权智能体   7 撤销智能体   0 返回",
            )?;
            if act == "0" {
                return Ok(());
            }
            let peer = required("设备 ID 前缀")?;
            run(match act.as_str() {
                "1" => C::Alias {
                    peer,
                    name: prompt("备注，留空清除")?,
                },
                "2" if confirm("允许管理接收、已发布目录、队列及中继配置")? => {
                    C::Admin {
                        action: Admin::Grant { peer },
                    }
                }
                "3" => C::Admin {
                    action: Admin::Revoke { peer },
                },
                "4" => C::Device(Device::Address(Address::Add {
                    peer,
                    address: required("主机:端口")?,
                })),
                "6" if confirm("允许使用 Linux 智能体和模型额度")? => C::Admin {
                    action: Admin::EnableAgent { peer },
                },
                "7" => C::Admin {
                    action: Admin::DisableAgent { peer },
                },
                "5" if confirm("解除配对并移除权限")? => {
                    C::Device(Device::Remove { peer })
                }
                _ => return Ok(()),
            })
        }
        "3" => {
            run(C::Share(Share::List))?;
            run(C::Admin {
                action: Admin::List,
            })?;
            run(
                match prompt(
                    "1 共享给设备   2 撤权   3 发布给管理员分配   4 取消发布   5 设置权限   0 返回",
                )?
                .as_str()
                {
                    "1" => C::Share(Share::Add {
                        access: Default::default(),
                        peer: peer()?,
                        id: required("目录 ID")?,
                        path: required("本地路径")?.into(),
                    }),
                    "2" => C::Share(Share::Remove {
                        peer: peer()?,
                        id: required("目录 ID")?,
                    }),
                    "3" => C::Admin {
                        action: Admin::Publish {
                            id: required("目录 ID")?,
                            path: required("本地路径")?.into(),
                        },
                    },
                    "5" => C::Share(Share::Access {
                        peer: peer()?,
                        id: required("目录 ID")?,
                        access: match prompt("1 只读  2 读写  3 完全管理（含移动、回收和直传）")?
                            .as_str()
                        {
                            "1" => crate::config::Access::Read,
                            "2" => crate::config::Access::Write,
                            "3" if confirm("允许移动、回收和转发文件")? => {
                                crate::config::Access::Manage
                            }
                            _ => return Ok(()),
                        },
                    }),
                    "4" if confirm("同时删除此目录的所有设备授权")? => C::Admin {
                        action: Admin::Unpublish {
                            id: required("目录 ID")?,
                        },
                    },
                    _ => return Ok(()),
                },
            )
        }
        "4" => {
            run(C::Tasks)?;
            run(
                match prompt("1 发送   2 浏览   3 下载   4 暂停队列   5 恢复   0 返回")?.as_str()
                {
                    "1" => C::Send {
                        peer: peer()?,
                        file: required("文件路径")?.into(),
                    },
                    "2" => {
                        let peer = peer()?;
                        let root = prompt("目录 ID，留空查看全部")?;
                        let path = if root.is_empty() {
                            None
                        } else {
                            Some(prompt("相对路径")?)
                        };
                        C::Ls {
                            peer,
                            root: (!root.is_empty()).then_some(root),
                            path,
                            offset: 0,
                        }
                    }
                    "3" => C::Get {
                        peer: peer()?,
                        root: required("目录 ID")?,
                        path: required("相对路径")?,
                    },
                    "4" => C::Pause { paused: true },
                    "5" => C::Pause { paused: false },
                    _ => return Ok(()),
                },
            )
        }
        "5" => {
            run(C::Diagnose)?;
            run(
                match prompt("1 设备名称   2 自动接收   3 中继地址   4 UDP 端口   0 返回")?.as_str()
                {
                    "1" => C::Name {
                        name: required("设备名称")?,
                    },
                    "2" => C::Receive {
                        enabled: confirm("开启自动接收")?,
                    },
                    "3" => C::Network {
                        relay: Some(prompt("中继主机:端口，留空关闭")?),
                        port: None,
                        relay_only: Some(false),
                    },
                    "4" => C::Network {
                        relay: None,
                        port: Some(required("端口")?.parse()?),
                        relay_only: None,
                    },
                    _ => return Ok(()),
                },
            )
        }
        "6" => {
            run(C::Diagnose)?;
            run(C::Logs)
        }
        _ => Ok(()),
    }
}

pub fn menu(path: &Path) -> Result<()> {
    if !path.exists() {
        let name = prompt("首次使用，请输入设备名称（默认 Linux）")?;
        invoke(
            path,
            C::Init {
                name: if name.is_empty() {
                    "Linux".into()
                } else {
                    name
                },
            },
            false,
        )?;
    }
    loop {
        let cfg = Config::read(path).context("配置读取失败")?;
        println!(
            "\nABox   ·   {}\n────────────────────────────────────────",
            env!("CARGO_PKG_VERSION")
        );
        match rpc(&cfg, &C::Status) {
            Ok(v) => {
                render(&C::Status, &v);
            }
            Err(_) => {
                println!("服务未启动。运行 abox run 或 systemctl --user start abox");
                return Ok(());
            }
        }
        println!(
            "  1  添加设备          2  设备与权限\n  3  共享目录          4  文件传输\n  5  名称与网络        6  诊断与日志\n  0  退出"
        );
        let Ok(choice) = prompt("选择") else { break };
        if choice == "0" {
            break;
        }
        if let Err(e) = choose(path, &choice) {
            eprintln!("{}", e.to_string().escape_debug())
        }
        if io::stdin().is_terminal() {
            prompt("回车返回")?;
        }
    }
    Ok(())
}
