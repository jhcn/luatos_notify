PROJECT = '780_Fwd'								-- 项目名，不能有空格
VERSION = '0.06.7'								-- 版本号，不能有空格

-- 全局变量，系统库
_G.sys	   = require 'sys'
_G.sysplus = require 'sysplus'

do
	-- 统一新老版本print行为
	-- https://gitee.com/openluat/LuatOS/commit/2635e00facb753e5513318f776c9e1a3f1514bc3
	local raw = print
	print = function(...)
		local n = select('#', ...)
		if n < 1 then
			return raw()
		end
		local t = {}
		for i = 1, n do
			t[i] = tostring(select(i, ...))
		end
		return raw(table.concat(t, ' '))
	end
end

-- 看门狗
if wdt then
	wdt.init(9000)
	sys.timerLoopStart(wdt.feed, 3000)
end

-- 关闭异常日志上报
if errDump then
	errDump.config(false)
end

-- 局部变量，用户库
local	config = require 'config'
local	module = require 'module'
local	   sim = require 'sim'
local	   led = require 'led'
local cellular = require 'cellular'
local	   fwd = require 'fwd'

do
	local s = config.system.log or {}
	log.setLevel(s.level or 2)						-- 日志级别，https://docs.openluat.com/osapi/core/log/#_4
	log.style(s.style or 0)							-- 日志风格，https://docs.openluat.com/osapi/core/log/#43-logstyleval
end

do
	mobile.setAuto(5000, 10000, 5)					-- SIM脱离后自动恢复/ms，搜索周围小区信息周期/ms，超时/s
	mobile.ipv6(config.system.network.IPv6 == 1)	-- IPv6开关
end

do
	local succ = sim.init(config.sim or {})
	print('个性设置', 'SIM卡', succ)
end

do
	pm.power(pm.WORK_MODE, 0)							-- 不休眠，全速模式
	do
		local d = config.io.default or {}
		gpio.setDefaultPull(d.pull or 0)				-- IO默认电平
		pm.ioVol(pm.IOVOL_ALL_GPIO, d.volt or 3300)		-- IO高电平时电压
	end

	-- IO电平(用户)
	for _, i in ipairs(config.io.custom or {}) do
		gpio.setup(i.gpio, i.pull == 1 and 1 or 0)
	end

	do
		local succ, res = led.init(config.io.led or {})
		print('LED指示灯', json.encode(res), succ)
	end

	-- 关闭供电，https://docs.openluat.com/osapi/core/pm/#_2
	for _, mod in ipairs({pm.GPS, pm.GPS_ANT, pm.CAMERA}) do
		pm.power(mod, false)
	end
end

do
	local usb = config.system.usb or {}

	-- dpdm(usb数据)，1开，0关。如关闭，2分钟后生效，而非即刻
	if usb.dpdm ~= 1 then
		sys.timerStart(pm.power, 1000 * 60 * 2, pm.USB, false)
	end

	-- 网卡，RNDIS 3，ECM 7
	if usb.nic == 1 then
		mobile.config(mobile.CONF_USB_ETHERNET, 3)
	end
end

do
	local c = config.forward or {}
	for _, v in ipairs({'smtp', 'http'}) do
		local e = fwd.init[v](c[v] or {})
		print('通知通道', v:upper(), table.concat(e, ', '))
	end
end

-- 手机号码校验
local function is_mobile(num)
	return #num == 11 and num:match('^1[3-9]')
end

do
	-- NITZ(基站)，NTP 对时成功均触发
	sys.subscribe('NTP_UPDATE', function()
		print('对时成功', os.time(), os.date())
	end)

	do
		local c = config.system.sync.time.enabled == 1
		mobile.syncTime(c)
		print('基站对时', not c and '关' or '开')
	end
end

-- 首次联网后的操作
sys.taskInit(function()

	-- 等待联网
	sys.waitUntil('IP_READY')

	-- 随机种子
	do
		local seed = tonumber(mcu.ticks() or os.clock()) or 0
		math.randomseed(seed)
		print('随机种子', seed)
	end

	-- 对时功能
	-- 如开启，基站优先，失败则改用SNTP
	do
		local cfg = config.system.sync.time or {}
		local srv = cfg.sntp or {}
		local gap = 1000 * 5
		local function func()
			local year = tonumber(os.date('%Y')) or 0
			if cfg.enabled ~= 1 or #srv < 1 or year > 2025 then return end
			sys.timerStart(function()
				gap = 1000 * 60 * 5
				socket.sntp(srv)
				func()
			end, gap)
		end
		func()
	end

	-- 开机通知
	if config.forward.start_msg == 1 then
		local content = {
			imsi	= sim.imsi,
			plmn	= sim.plmn,
			iccid	= sim.iccid,
			number	= sim.number,
			brand	= sim.brand,
			apn		= cellular.apn(),
			rsrp	= cellular.rsrp(),
			csq		= cellular.csq(),
			muid	= module.muid,
			imei	= module.imei,
			vbat	= module.vbat(),
			temp	= module.temp(),
			uptime	= module.uptime()
		}
		-- 转为字符串
		local txt = {}
		for k, v in pairs(content) do
			txt[#txt + 1] = string.format('%-10s%s', k, v)
		end
		fwd.add({
			typ		= 'msg',
			content = table.concat(txt, '\n'),
			from	= module.name
		})
	end

end)

do
	-- 重置LTE协议栈
	local function rst(e)
		print('网络重置', '原因', e)
		mobile.reset()
	end

	do
		local rdy = false
		do
			local dns = config.system.network.dns or {}
			-- 每次IP_READY
			sys.subscribe('IP_READY', function(ip, adapter)
				print('已联网', adapter, socket.localIP())
				rdy = true
				for i, v in ipairs(dns) do
					socket.setDNS(adapter, i, v)
					print('网卡', adapter, 'DNS', i, v)
				end
			end)
		end

		-- IP_READY检测
		-- 场景 1 开机未联网 2 断网未恢复联网
		sys.subscribe('IP_LOSE', function()
			rdy = false
			sys.taskInit(function()
				local succ = sys.waitUntil('IP_READY', 1000 * 10)
				-- 两者皆为false，条件才成立
				if not (rdy or succ) then
					rst('开机/断网，超时未联网')
				end
			end)
		end)
	end
	
	do
		local rdy = false

		-- 每次SMS_READY
		sys.subscribe('SMS_READY', function()
			rdy = true
			print('短信功能', '就绪')
		end)

		-- SMS_READY检测
		do
			-- 开关关闭，不检测
			-- 命中例外，不检测
			local chk = config.system.check.ready.sms == 1
			local bsp = rtos.bsp():lower()

			-- 命中例外时，赋值chk为false
			for _, v in ipairs({ '780epv', '718pv' }) do
				if (bsp:endsWith(v)) then
					chk = false
				end
			end

			-- chk为false时，不检测
			if chk then
				sys.subscribe('IP_LOSE', function()
					rdy = false
					sys.taskInit(function()
						local succ = sys.waitUntil('SMS_READY', 1000 * 20)
						-- 两者皆为false，条件才成立
						if not (rdy or succ) then
							rst('短信功能超时未就绪')
						end
					end)
				end)
			end
			-- 不支持SMS_READY的底层，将造成周期性mobile.reset()。不确定时，保持功能关闭
			-- https://gitee.com/openLuat/LuatOS/releases/tag/v1118.ec618.release
			-- https://gitee.com/openLuat/LuatOS/releases/tag/v2020.ec7xx.release
		end
	end
end

do
	-- 每次SIM卡RDY
	sys.subscribe('SIM_IND', function(status, value)
		if status ~= 'RDY' then return end
		mobile.config(mobile.CONF_STATICCONFIG, 1)	-- 开启静态网络优化
		mobile.config(mobile.CONF_QUALITYFIRST, 2)	-- 网络切换以信号质量优先
	end)

	-- 首次SIM卡RDY
	sys.taskInit(function()
		local _, status = sys.waitUntil('SIM_IND')
		if status ~= 'RDY' then return end
		sys.publish('IP_LOSE')
	end)
end

do
	-- 短信发送结果
	sys.subscribe('SMS_SENT', function(result)
		print('发送短信', (result and '成功' or '失败'))
	end)

	-- 收到短信
	sys.subscribe('SMS_INC', function(num, txt)
		fwd.add({
			typ		= 'sms',
			content = txt,
			from	= num,
			me		= sim.number
		})
	end)

	-- 短信指令
	do
		-- 构建管理员号码名单
		local admins = {}
		for i, v in ipairs(config.system.admin or {}) do
			admins[v] = i
		end

		-- 收到短信
		sys.subscribe('SMS_INC', function(from, content)
			if next(admins) and not admins[from] then return end 			 -- 名单为空或来信号码在名单内接收指令，否则中止
			local parts = content:split('/') 								 -- 以/为关键词分割短信内容，不保留空白片段
			if (table.remove(parts, 1)):lower() ~= 'cmd' then return end     -- 不是指令，中止 依据为是否以cmd/开头
			if not next(parts) then return end 								 -- 指令不全，中止

			local cmd 	 = (parts[1] or ''):lower()				 		  	 -- 指令类型
			local target = tonumber(parts[2]) and parts[2] or nil 			 -- 对方号码
			local body   = #parts > 2 and table.concat(parts, '/', 3) or nil -- 拼接剩余内容，例如发出短信的内容

			-- 重启系统，示例 cmd/reboot
			if cmd == 'reboot' then
				print('短信指令', '重启系统')
				sys.publish('sys_reboot')

			-- 发出短信，示例 cmd/sms/10001/108
			elseif cmd == 'sms' and target and body then
				print('短信指令', '发送短信', '对方号码', target, '内容', body)
				sms.send(target, body, false)

			-- 拨打电话，示例 cmd/call/1008611
			elseif cmd == 'call' and target then
				print('短信指令', '拨打电话', target)
				cc.dial(sim.id, target)
			end
		end)
	end
end

-- VoLTE功能
do
	local e = {
		['READY']			 = '就绪',
		['PLAY']			 = '正振铃',
		['INCOMINGCALL']	 = '有电话呼入',
		['CONNECTED']		 = '电话接通，通话开始',
		['SPEECH_START']	 = '通话建立',
		['DISCONNECTED']	 = '通话断开',
		['ANSWER_CALL_DONE'] = '接听电话，已执行',
		['HANGUP_CALL_DONE'] = '挂断电话，已执行'
	}

	-- 被叫状态, 振铃次数，最新通话号码
	local incall, cnt, num = false, 0, nil

	-- v为1时，振铃，cnt + 1 incall = true
	-- v为0时，挂断，cnt = 0 incall = false
	local function upd(v)
		incall = v == 1
		cnt	   = v == 1 and cnt + 1 or 0
	end

	sys.subscribe('CC_IND', function(status)
			if status == 'READY' then cc.init(0)
		elseif status == 'HANGUP_CALL_DONE'
			or status == 'DISCONNECTED' then upd(0)
		elseif status == 'INCOMINGCALL' then
			-- 首次振铃，创建转发任务
			if not incall then
				fwd.add({
					typ		= 'call',
					content = '有新的致电',
					from	= cc.lastNum(),
					me		= sim.number
				})
			end

			-- 刷新振铃数
			upd(1)

			-- 振铃超过阈值挂断
			if cnt > 2 then
				cc.hangUp(sim.id)
			end
		end
		print('语音通话/VoLTE', e[status] or '', status, cc.lastNum(), incall, cnt)
	end)
end

do
	-- 重启系统
	sys.subscribe('sys_reboot', function()
		if fwd.pend() > 0 then
			sys.timerStart(sys.publish, 3000, 'sys_reboot')
		else
			pm.reboot()
		end
	end)

	-- 定时重启，以小时为单位
	local t = config.system.auto.reboot or 0
	if t > 0 then
		sys.timerStart(sys.publish, 1000 * 60 * 60 * t, 'sys_reboot')
	end
end

print('脚本详情', PROJECT, VERSION, 'https://github.com/jhcn/780_Fwd')

--[[关于lua语法的一些说明

do end块可限制变量作用域

ipairs  遍历连续的整数索引  有序  遇nil停止
pairs   遍历键值对		  无序  不保证顺序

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

sys.run()