return {
	forward = {
		start_msg = 1,
		http = {
			service = {
				wecom = {
					enabled = 0,
					url     = 'https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=xxx'
				},
				feishu = {
					enabled = 0,
					url     = 'https://open.feishu.cn/open-apis/bot/v2/hook/xxx',
				},
				dingtalk = {
					enabled = 0,
					url     = 'https://oapi.dingtalk.com/robot/send?access_token=xxx'
				},
				bark = {
					enabled = 0,
					url     = 'https://api.day.app/xxx'
				},
				telegram = {
					enabled = 0,
					url     = 'https://workers.999909.xyz/telegram/bot123:abc/sendMessage',
					chat_id = '12345'
				},
				discord = {
					enabled = 0,
					url     = 'https://workers.999909.xyz/discord/api/webhooks/123/abc'
				},
				huaiot = {
					enabled = 0,
					url     = '',
					auth    = ''
				}
			},
			options = {
				timeout = 20,
				retries = 10
			}
		},
		smtp = {
			enabled = 0,
			account = {
				from = '123@qq.com',
				auth = 'xxx',
				host = 'smtp.qq.com',
				port = 465,
				ssl  = 1
			},
			rcpts = {
				'huadev@icloud.com',
				'1234@p.sb'
			},
			options = {
				timeout = 20,
				retries = 10
			}
		}
	},
	system = {
		admin = { '13000000001', '13000000002' },
		check = {
			ready = {
				sms = 0
			}
		},
		auto = {
			reboot = 24
		},
		sync = {
			time = {
				enabled = 1,
				sntp    = { 'time.apple.com', 'time.windows.com', 'time.999909.xyz' }
			}
		},
		network = {
			IPv6 = 1,
			dns  = { '180.184.2.2', '119.29.29.29' }
		},
		usb = {
			dpdm = 1,
			nic  = 0
		},
		log = {
			level = 2,
			style = 1
		}
	},
	io = {
		default = {
			volt = 3300,
			pull = 0
		},
		custom = {
			{ gpio = 23, pull = 1 },
			{ gpio = 29, pull = 1 }
		},
		led = {
			{ gpio = 30, pull = 0, role = 'network' },
			{ gpio = 27, pull = 0, role = 'event' }
		}
	},
	sim = {
		['89860000000000000001'] = { number = '13900000001', brand  = '中国移动' },
		['89860000000000000002'] = { number = '13900000002' }
	}
}

--[[使用说明

	时间同步     基站优先（不消耗流量），不成功则切换为ntp服务器（消耗流量）
	SMTP        连接方式尚不支持STARTTLS，请使用明文或SSL/TLS。典型端口，明文：25，SSL/TLS：465

	ctrl        可短信控制模块的号码，留空代表任意号码，不可被控制可填不存在的号码如000
	reboot      定时重启模块，单位小时，0则不重启

	飞书 安全设置仅支持 "自定义关键词"。关键词为你的手机号及nil(两者，非二选一)，此为可选设置
	钉钉 安全设置仅支持 "自定义关键词"。关键词为你的手机号及nil(两者，非二选一)

--]]