if frmRegView == nil then
    regLabels  = {}
    lastValues = {}
    bpAddress  = nil
    orderMode  = "debug"
    COLOR_RED   = 0x000000FF
    COLOR_GREEN = 0x00008000
    ORDER_DEBUG_64 = {"RAX","RBX","RCX","RDX","RSI","RDI","RBP","RSP",
                      "R8","R9","R10","R11","R12","R13","R14","R15","RIP"}
    ORDER_CPU_64   = {"RAX","RCX","RDX","RBX","RSP","RBP","RSI","RDI",
                      "R8","R9","R10","R11","R12","R13","R14","R15","RIP"}
    snapRegs   = nil
    snapValid  = false
    snapStack  = {}
    function getCurrentOrder()
        return (orderMode == "cpu") and ORDER_CPU_64 or ORDER_DEBUG_64
    end
    function removeRecordedBreakpoint()
        if bpAddress == nil then
            return false, "当前没有记录断点"
        end
        local ok, err = pcall(function()
            debug_removeBreakpoint(bpAddress)
        end)
        if ok then
            return true
        else
            return false, tostring(err)
        end
    end
    function readRegisters()
        local r = {}
        r.RAX=RAX; r.RBX=RBX; r.RCX=RCX; r.RDX=RDX
        r.RSI=RSI; r.RDI=RDI; r.RBP=RBP; r.RSP=RSP
        r.R8=R8;   r.R9=R9;   r.R10=R10; r.R11=R11
        r.R12=R12; r.R13=R13; r.R14=R14; r.R15=R15
        r.RIP=RIP
        return r
    end
    function refreshRegs()
        if frmRegView == nil then return end
        local regs = readRegisters()
        for name, lbl in pairs(regLabels) do
            local v = regs[name]
            if v ~= nil then
                lbl.Caption = string.format("%s = %016X", name, v)
                if lastValues[name] ~= nil and lastValues[name] ~= v then
                    lbl.Font.Color = COLOR_RED
                else
                    lbl.Font.Color = COLOR_GREEN
                end
                lastValues[name] = v
            end
        end
    end
    function getCallAtRip()
        local rip = snapRegs and snapRegs.RIP
        if not rip then return nil, "无 RIP 快照" end
        local ok, s = pcall(disassemble, rip)
        if not ok or type(s) ~= "string" then
            return nil, "disassemble 失败"
        end
        local addr, bytes, rest = s:match("^%s*([^%-]+)%s*%-%s*(.-)%s*%-%s*(.+)$")
        if not rest then
            return nil, "无法解析反汇编字符串: " .. s
        end
        local opcode, extra = rest:match("^(.-)%s*:%s*(.+)$")
        opcode = (opcode or rest):match("^%s*(.-)%s*$")
        local mnem, operand = opcode:match("^(%S+)%s+(.+)$")
        if not mnem then mnem, operand = opcode, "" end
        if mnem:lower() ~= "call" then
            return nil, "当前指令不是 call: " .. opcode
        end
        return operand
    end
    function resolveCallTarget(operand)
        if not operand then return nil, "空操作数" end
        operand = operand:match("^%s*(.-)%s*$")
        local reg = operand:match("^[Rr]([A-Za-z0-9]+)$")
        if reg then
            local name = ("R" .. reg):upper()
            local v = snapRegs and snapRegs[name]
            if v and v ~= 0 then
                return v
            end
            return nil, "寄存器 " .. name .. " 值为 0"
        end
        local imm = operand:match("^0x(%x+)$") or operand:match("^([%x]+)$")
        if imm then
            return tonumber(imm, 16)
        end
        local inner = operand:match("%[(.-)%]")
        if inner then
            local r, off = inner:match("^%s*([Rr][A-Za-z0-9]+)%s*([%+%-].-)$")
            if not r then
                r = inner:match("^%s*([Rr][A-Za-z0-9]+)%s*$")
                off = "0"
            end
            if r then
                local name = r:upper()
                local base = snapRegs and snapRegs[name] or 0
                local offset = 0
                if off and off ~= "" then
                    local sign, hexv = off:match("^%s*([%+%-])%s*0x(%x+)%s*$")
                    if not hexv then
                        sign, hexv = off:match("^%s*([%+%-])%s*(%x+)%s*$")
                    end
                    if hexv then
                        offset = tonumber(hexv, 16) or 0
                        if sign == "-" then offset = -offset end
                    end
                end
                local addr = base + offset
                local ok, ptr = pcall(function() return readPointer(addr) end)
                if ok and ptr and ptr ~= 0 then
                    return ptr
                end
                return nil, string.format("读取指针失败: [%s+%X]", name, offset)
            end
        end
        return nil, "无法解析 call 操作数: " .. operand
    end
    function onBreakpoint()
        snapRegs  = readRegisters()
        snapValid = true
        snapStack = {}
        local baseShadow = tonumber(edtShadow and edtShadow.Text, 16) or 0x20
        for i = 0, 7 do
            local ok, v = pcall(readPointer, snapRegs.RSP + baseShadow + i * 8)
            snapStack[i + 1] = (ok and v) or 0
        end
        refreshRegs()
        return 0
    end
    function updateBpUI()
        if frmRegView == nil then return end
        if bpAddress ~= nil then
            btnSet.Caption     = "移除断点"
            frmRegView.Caption = string.format("寄存器 - 断点 @ %X", bpAddress)
            lblStatus.Caption  = string.format("当前断点 @ %X", bpAddress)
        else
            btnSet.Caption     = "设置断点"
            frmRegView.Caption = "寄存器 - 未设断点"
            lblStatus.Caption  = "未设置断点"
        end
    end
    function rebuildRegRows()
        for _, lbl in pairs(regLabels) do
            lbl.Destroy()
        end
        regLabels  = {}
        lastValues = {}
        local order = getCurrentOrder()
        local startY = 180
        for i, name in ipairs(order) do
            local lbl = createLabel(frmRegView)
            lbl.Caption = name .. " = --------"
            lbl.Left = 10
            lbl.Top = startY + (i - 1) * 24
            lbl.Width = 350
            lbl.Font.Style = '[fsBold]'
            lbl.Font.Color = COLOR_GREEN
            regLabels[name] = lbl
        end
        frmRegView.Height = startY + #order * 24 + 60
        updateBpUI()
    end
    function calcStackAlloc(shadow, stackArgs)
        local base = shadow + stackArgs * 8
        while (base + 8) % 16 ~= 0 do base = base + 8 end
        return base
    end
    function buildCallTemplate(callAddr, shadow, stackArgs)
        local regs  = snapRegs or {}
        local lines = {}
        local alloc = calcStackAlloc(shadow, stackArgs)
        table.insert(lines, string.format("sub rsp,%X", alloc))
        table.insert(lines, string.format("mov rcx,%016X", regs.RCX or 0))
        table.insert(lines, string.format("mov rdx,%016X", regs.RDX or 0))
        table.insert(lines, string.format("mov r8,%016X",  regs.R8  or 0))
        table.insert(lines, string.format("mov r9,%016X",  regs.R9  or 0))
        for i = 1, stackArgs do
            local v = (snapStack and snapStack[i]) or 0
            table.insert(lines, string.format("mov [rsp+%X],%016X",
                shadow + (i - 1) * 8, v))
        end
        table.insert(lines, string.format("call %016X", callAddr))
        table.insert(lines, string.format("add rsp,%X", alloc))
        table.insert(lines, "ret")
        return table.concat(lines, "\n")
    end
    frmRegView = createForm()
    frmRegView.Width = 380
    frmRegView.Height = 700
    frmRegView.Position = poScreenCenter
    frmRegView.BorderStyle = 'bsSizeable'
    frmRegView.BorderIcons = '[biSystemMenu,biMinimize]'
    local lblAddr = createLabel(frmRegView)
    lblAddr.Caption = "地址:"
    lblAddr.Left = 10; lblAddr.Top = 10; lblAddr.Width = 40
    edtAddr = createEdit(frmRegView)
    edtAddr.Left = 50; edtAddr.Top = 8; edtAddr.Width = 310
    edtAddr.Text = ""
    btnSet = createButton(frmRegView)
    btnSet.Caption = "设置断点"
    btnSet.Left = 10; btnSet.Top = 38; btnSet.Width = 350
    btnSet.Height = 28
    lblStatus = createLabel(frmRegView)
    lblStatus.Caption = "未设置断点"
    lblStatus.Left = 10; lblStatus.Top = 72; lblStatus.Width = 350
    local lblOrder = createLabel(frmRegView)
    lblOrder.Caption = "顺序:"
    lblOrder.Left = 10; lblOrder.Top = 92; lblOrder.Width = 40
    cboOrder = createComboBox(frmRegView)
    cboOrder.Left = 50; cboOrder.Top = 90; cboOrder.Width = 310
    cboOrder.Style = 'csDropDownList'
    cboOrder.Items.add("调试器顺序")
    cboOrder.Items.add("CPU 编码顺序")
    cboOrder.ItemIndex = 0
    cboOrder.OnChange = function(sender)
        orderMode = (cboOrder.ItemIndex == 1) and "cpu" or "debug"
        rebuildRegRows()
    end
    local lblStack = createLabel(frmRegView)
    lblStack.Caption = "栈顶参数个数:"
    lblStack.Left = 10; lblStack.Top = 120; lblStack.Width = 90
    edtStackArgs = createEdit(frmRegView)
    edtStackArgs.Left = 105; edtStackArgs.Top = 118; edtStackArgs.Width = 70
    edtStackArgs.Text = "0"
    local lblShadow = createLabel(frmRegView)
    lblShadow.Caption = "分配的栈顶空间:"
    lblShadow.Left = 185; lblShadow.Top = 120; lblShadow.Width = 100
    edtShadow = createEdit(frmRegView)
    edtShadow.Left = 290; edtShadow.Top = 118; edtShadow.Width = 70
    edtShadow.Text = "20"
    btnGen = createButton(frmRegView)
    btnGen.Caption = "生成自动汇编脚本"
    btnGen.Left = 10; btnGen.Top = 146; btnGen.Width = 350
    btnGen.Height = 28
    rebuildRegRows()
    btnSet.OnClick = function()
        if bpAddress ~= nil then
            local addr = bpAddress
            local ok, err = removeRecordedBreakpoint()
            bpAddress = nil
            lastValues = {}
            snapValid = false
            updateBpUI()
            if ok then
                lblStatus.Caption = string.format("已移除断点 @ %X", addr)
            else
                lblStatus.Caption = "移除失败: " .. err
            end
            return
        end
        local addrText = edtAddr.Text
        addrText = addrText:match("^%s*(.-)%s*$")
        if addrText == "" then
            lblStatus.Caption = "地址为nil，已跳过"
            return
        end
        local ok, addr = pcall(getAddress, addrText)
        if not ok or type(addr) ~= "number" or addr == 0 then
            lblStatus.Caption = "当前地址:" .. addrText .. "无效"
            return
        end
        if bpAddress ~= nil then
            removeRecordedBreakpoint()
            bpAddress = nil
        end
        lastValues = {}
        snapValid = false
        local ok2, err = pcall(function()
            debug_setBreakpoint(addr, 1, bptExecute, bpmDebugRegister, onBreakpoint)
        end)
        if ok2 then
            bpAddress = addr
            updateBpUI()
        else
            lblStatus.Caption = "设置失败: " .. tostring(err)
        end
    end
    btnGen.OnClick = function()
        if not snapValid then
            lblStatus.Caption = "请先命中断点再生成"
            return
        end
        local operand, err = getCallAtRip()
        if not operand then
            lblStatus.Caption = "自动识别失败: " .. tostring(err)
            return
        end
        local callAddr, err2 = resolveCallTarget(operand)
        if not callAddr then
            lblStatus.Caption = "Call 目标解析失败: " .. tostring(err2)
            return
        end
        local stackArgs = tonumber(edtStackArgs.Text) or 0
        local shadow    = tonumber(edtShadow.Text, 16) or 0x20
        local template = buildCallTemplate(callAddr, shadow, stackArgs)
        local aaScript = string.format([==[
[ENABLE]
alloc(function,1024)
createthread(function)
function:
%s
[DISABLE]
dealloc(function)
]==], template)
        local list = getAddressList()
        local rec = list.createMemoryRecord()
        rec.Description = string.format("调用 @ %X", callAddr)
        rec.Type = vtAutoAssembler
        rec.Script = aaScript
        list:refresh()
        pcall(function() clipboard_set(aaScript) end)
        showMessage("已生成自动汇编脚本")
        lblStatus.Caption = string.format("已生成并添加条目 (call=%X)", callAddr)
    end
    frmRegView.OnClose = function(sender)
        frmRegView = nil
        return caFree
    end
    frmRegView:show()
end
