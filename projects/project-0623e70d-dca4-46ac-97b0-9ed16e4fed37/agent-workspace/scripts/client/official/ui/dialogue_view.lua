-- 对话皮肤端契约。根节点负责控件映射和布局；点击继续只回传用户操作。
local View = {}
local bindings = {}

function View.bind(root, show, hide)
    local binding = {show = show, close = hide}
    bindings[root] = binding
    return function()
        if bindings[root] ~= binding then return end
        bindings[root] = nil
        if binding.onRemoved then binding.onRemoved() end
    end
end

-- WPrefab 加载器可能保留一层包装；仅在当前模板实例内寻找已就绪的视图。
function View.find(instance)
    for root, binding in pairs(bindings) do
        if not root:Equals(nil) and (root == instance or root.transform:IsChildOf(instance.transform)) then
            return binding
        end
    end
end

return View
