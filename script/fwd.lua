-- 队列
local jobs = {}

-- 设置，初始化后才有值
local sets = {}

-- HTTP User-Agent
local user_agent = string.format('Mozilla/5.0 (%s)', table.concat({
	'compatible', rtos.version(), hmeta.model(), hmeta.hwver(), rtos.bsp()
}, '; '))

-- 将字符串进行base64编码
local function b64e(str) return string.toBase64(tostring(str)) end

-- IPv6可用，随机返回true，false
-- IPv6离线，返回false
local function ipv6_roll() return select(4, socket.localIP()) ~= nil and math.random(2) == 1 end

local build = {

	-- 返回 method, url, headers, body

	-- 微信
	wecom = function(cfg, data)
		return 'POST', cfg.url, {
			['Content-Type'] = 'application/json; charset=utf-8'
		}, json.encode({
			text = {
				content = table.concat({data.content or '', data.from or '', data.me or ''}, '\n')
			},
			msgtype = 'text'
		})
	end,

	-- 飞书
	feishu = function(cfg, data)
		return 'POST', cfg.url, {
			['Content-Type'] = 'application/json; charset=utf-8'
		}, json.encode({
			content = {
				text = table.concat({data.content or '', data.from or '', data.me or ''}, '\n')
			},
			msg_type = 'text'
		})
	end,

	-- dingtalk/钉钉
	dingtalk = function(cfg, data)
		return 'POST', cfg.url, {
			['Content-Type'] = 'application/json; charset=utf-8'
		}, json.encode({
			text = {
				content = table.concat({data.content or '', data.from or '', data.me or ''}, '\n')
			},
			msgtype = 'text'
		})
	end,

	-- bark
	bark = function(cfg, data)
		return 'POST', cfg.url, {
			['Content-Type'] = 'application/json; charset=utf-8'
		}, json.encode({
			group = data.typ,
			body  = table.concat({data.content or '', data.from or '', data.me or ''}, '\n')
		})
	end,

	-- TelegramBot
	telegram = function(cfg, data)
		local content, from, me = data.content, data.from, data.me
		return 'POST', cfg.url, {
			['Content-Type'] = 'application/json; charset=utf-8'
		}, json.encode({
			parse_mode = 'MarkdownV2',
			chat_id    = tonumber(cfg.chat_id),
			text       = table.concat({
				content and string.format('`%s`', content) or '',
				from 	and string.format('`%s`', from)    or '',
				me 		and string.format('||%s||', me)    or ''
			}, '\n')
		})
	end,

	-- Discord
	discord = function(cfg, data)
		return 'POST', string.format('%s%s', cfg.url, '?wait=true'), {
			['Content-Type'] = 'application/json; charset=utf-8',
		}, json.encode({
			username = data.typ,
			content  = table.concat({data.content or '', data.from or '', data.me or ''}, '\n')
		})
	end,

	-- 私人接口
	huaiot = function(cfg, data)
		return 'POST', string.format('%s/%s/', cfg.url, data.typ or 'msg'), {
			['Content-Type'] = 'application/json; charset=utf-8',
			['X-Auth'] = cfg.auth
		}, json.encode({
			['content'] = tostring(data.content),
			['from'] 	= tostring(data.from),
			['in'] 		= tostring(data.from),
			['to'] 		= tostring(data.me)
		})
	end

}


local rxbuf = zbuff.create(2048)	-- 缓冲区
local step  = 1 					-- 状态机

-- SMTP回调
local function smtp_talk(flow, netc, event, param)
	-- 未知错误
	if param ~= 0 then
		sys.publish('sock_dis')
		return
	end

		if event == socket.LINK then
	elseif event == socket.ON_LINE then
		step = 1
		print('SMTP', '连接建立，等待服务器欢迎语')
	elseif event == socket.EVENT then
		rxbuf:del()
		socket.rx(netc, rxbuf)
		local resp = rxbuf:toStr(0, rxbuf:used())
		local curr = flow[step]
		resp = resp:gsub('[\r\n]', ' ')
		print('SMTP', '收', resp)
		if not curr or not resp:startsWith(curr[1] or '') then
			-- 响应码不符预期，中断，快速失败
			-- 流程按预期走完，结束，操作成功
			print('SMTP', '结束')
			sys.publish('sock_dis', not curr)
			return
		end
		step = step + 1
		local cmd = type(curr[2]) == 'function' and curr[2]() or curr[2]
		print('SMTP', '发', curr[3] or cmd)
		socket.tx(netc, cmd .. '\r\n')
		socket.wait(netc)
	elseif event == socket.TX_OK then
		socket.wait(netc)
	elseif event == socket.CLOSE then
		sys.publish('sock_dis')
	end
end

local run = {
	-- 运行HTTP
	http = function(data, fid)
		sys.taskInit(function()
			local options = sets.http.options
			local method, url, headers, body, attempt = data.method, data.url, data.headers, data.body, data.attempt or 1

			local code, _, res = http.request(method, url, headers, body, {
				timeout = 1000 * options.timeout,
				ipv6    = ipv6_roll()
			}).wait()

			print('HTTP', '结果', code, res)

			-- http请求不成功且重试次未达上限时，加回队列。首次不计重试次数
			-- 响应代码非200判定为失败
			if code ~= 200 and attempt < options.retries then
				data['attempt'] = attempt + 1
				jobs[#jobs + 1] = data
			end

			sys.publish(fid)
		end)
	end,

	-- 发送邮件
	smtp = function(data, fid)
		sys.taskInit(function()
			local account = sets.smtp.account
			local options = sets.smtp.options

			-- 邮件正文每76字符切割为一行
			local bdb64 = b64e(data.body)
			local bdprt = {}
			for i = 1, #bdb64, 76 do
				bdprt[#bdprt + 1] = bdb64:sub(i, i + 75)
			end

			-- 邮件报文打包
			local packet = {
				string.format('From: =?UTF-8?B?%s?= <%s>', b64e(rtos.bsp()), account.from),
				string.format('To: <%s>', data.to),
				string.format('Subject: =?UTF-8?B?%s?=', b64e(data.subject)),
				'MIME-Version: 1.0',
				'Content-Type: text/plain; charset=UTF-8',
				'Content-Transfer-Encoding: base64',
				'', table.concat(bdprt, '\r\n'), '.'
			}

			-- 定义线性流程：{期望响应码(上一步), 本次指令, 指令描述}
			local flow = {
				{'220', string.format('EHLO [172.16.0.%d]', math.random(1, 254))},
				{'250', 'AUTH LOGIN'},
				{'334', b64e(account.from), '邮箱账户'},
				{'334', b64e(account.auth), '账户密码'},
				{'235', string.format('MAIL FROM:<%s>', account.from)},
				{'250', string.format('RCPT TO:<%s>', data.to)},
				{'250', 'DATA'},
				{'354', table.concat(packet, '\r\n'), '邮件内容'},
				{'250', 'QUIT'}
			}

			local netc = socket.create(nil, function(netc, event, param)
				smtp_talk(flow, netc, event, param)
			end)

			socket.debug(netc, false)
			socket.config(netc, nil, nil, account.ssl == 1)
			sys.wait(100)

			local sent = false
			local succ = socket.connect(netc, account.host, account.port, ipv6_roll())
			if succ then
				local _, ok = sys.waitUntil('sock_dis', 1000 * options.timeout)
				sent = ok
			end

			local attempt = data.attempt or 1
			if not sent and attempt < options.retries then
				data['attempt'] = attempt + 1
				jobs[#jobs + 1] = data
			end

			socket.close(netc)
			socket.release(netc)

			print('SMTP', '发送邮件', not sent and '失败' or '成功')
			print('SMTP', '连接断开')

			sys.publish(fid)
		end)
	end
}

local fwd = {

	-- 待处理任务数
	pend = function()
		return #jobs
	end,

	init = {
		-- 构建HTTP通知清单
		http = function(cfg)
			local actives = {}
			local configs = {}
			for chl, set in pairs(cfg.service) do
				if set.enabled == 1 then
					actives[#actives + 1] = chl
					configs[chl] = set
				end
			end

			-- 赋值
			local opts = cfg.options or {}
			sets['http'] = {
				actives = actives,
				configs = configs,
				options = {
					retries = tonumber(opts.retries) or 10,
					timeout = math.max(20, tonumber(opts.timeout) or 20)
				}
			}
			return actives
		end,

		-- 初始化SMTP
		smtp = function(cfg)
			local rcpts = (type(cfg.rcpts) == 'table' and next(cfg.rcpts) and cfg.enabled == 1) and cfg.rcpts or {}
			local  opts = cfg.options or {}
			sets['smtp'] = {
				account = cfg.account or {},
				rcpts 	= rcpts,
				options = {
					retries = tonumber(opts.retries) or 10,
					timeout = math.max(20, tonumber(opts.timeout) or 20)
				}
			}
			return rcpts
		end
	},

	add = function(data)

		do
			-- 向队列添加HTTP任务
			local act = sets.http.actives or {}
			local cfg = sets.http.configs or {}
			for _, chl in ipairs(act) do
				local method, url, headers, body = build[chl](cfg[chl], data)
				if method and url then
					headers['User-Agent'] = user_agent
					jobs[#jobs + 1] = {
						msgtyp  = 'http',
						method  = method,
						url     = url,
						headers = headers,
						body    = body
					}
				end
			end
		end

		do
			-- 向队列添加SMTP任务
			local sj = (data.content or ''):match('【(.-)】') or (data.typ or ''):upper()
			local bd = table.concat({data.content or '', '', data.from or '', data.me or ''}, '\n')
			for _, rc in ipairs(sets.smtp.rcpts or {}) do
				jobs[#jobs + 1] = {
					msgtyp  = 'smtp',
					subject = sj,
					body 	= bd,
					to 		= rc
				}
			end
		end

		sys.publish('job_enq')
	end

}

-- 队列处理
sys.taskInit(function()
	sys.waitUntil('IP_READY')
	local seq = 1
	while true do
		if not next(jobs) then
			sys.waitUntil('job_enq')
		else
			local fid = table.concat({'fwd', 'id', seq}, '_')
			local job = table.remove(jobs, 1)
			print(json.encode(job))
			run[job.msgtyp](job, fid)
			sys.waitUntil(fid, 1000 * 60 * 10)
			sys.wait(100)
			seq = seq + 1
			print(fid, '结束', '剩余', #jobs, '\n\n')
			collectgarbage('collect')
		end
	end
end)

return fwd

--[[说明及接口文档

飞书 安全设置仅支持 "自定义关键词"。关键词为你的手机号及nil(两者，非二选一)，此为可选设置
钉钉 安全设置仅支持 "自定义关键词"。关键词为你的手机号及nil(两者，非二选一)

依赖时间的操作需谨慎，模组无法可靠提供正确值，可能造成服务不可用

https://developer.work.weixin.qq.com/document/path/91770                                  微信
https://open.feishu.cn/document/client-docs/bot-v3/add-custom-bot#5a997364                飞书
https://open.dingtalk.com/document/development/custom-robots-send-group-messages          钉钉
https://bark.day.app/#/tutorial                                                           Bark
https://core.telegram.org/bots/api#sendmessage                                            Telegram
https://docs.discord.com/developers/resources/webhook#execute-webhook                     Discord

https://workers.999909.xyz/bark/
https://workers.999909.xyz/telegram/
https://workers.999909.xyz/discord/
https://workers.999909.xyz/iot/api/obj/

table中不符合规范的键名需要使用['键名']，反之省略
可以始终以['键名']格式书写，以应对不确定的情况


在lua中连续序列的table判空有多种方案，方案1性能占优

local t = {}
if not t[1] then
	print('空table，方案1')
end

if not next(t) then
	print('空table，方案2')
end

if #t < 1 then
	print('空table，方案3')
end

--]]