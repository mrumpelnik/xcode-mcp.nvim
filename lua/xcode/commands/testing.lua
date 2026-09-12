local test = require("xcode.testing.test")
local test_explorer = require("xcode.test_explorer")
local test_plans = require("xcode.testing.plans")
local status = require("xcode.ui.status")
local command_factory = require("xcode.commands.create")
local command_args = require("xcode.commands.args")

local M = {}

local create = command_factory.create
local create_many = command_factory.create_many

function M.setup()
  create_many({ "XcodeGetTestList", "XcodeTestExplorer" }, function()
    test_explorer.open()
  end, {
    desc = "Open the active Xcode test explorer",
  })
  create("XcodeToggleTestExplorer", function()
    test_explorer.toggle()
  end, {
    desc = "Toggle the active Xcode test explorer",
  })
  create("XcodeRefreshTests", function()
    if test_explorer.is_open() then
      test_explorer.refresh()
    else
      test_explorer.open()
    end
  end, { desc = "Refresh the active Xcode test explorer" })
  create("XcodeListTestPlans", function()
    test_plans.show()
  end, { desc = "List Xcode test plans" })
  create("XcodeSwitchTestPlan", function(args)
    local value = command_args.value(args)
    if value == "" then
      test_plans.select_test_plan()
    else
      test_plans.switch(value)
    end
  end, { nargs = "?", complete = test_plans.complete, desc = "Switch the active Xcode test plan" })
  create("XcodeSelectTestPlan", function()
    test_plans.select_test_plan()
  end, {
    desc = "Select the active Xcode test plan",
  })
  create("XcodeToggleTestPlans", function()
    test_plans.toggle()
  end, { desc = "Toggle Xcode test plans" })
  create("XcodeTestStatus", function()
    status.show_test()
  end, { desc = "Show Xcode test status" })
  create("XcodeToggleTestStatus", function()
    status.toggle_test()
  end, { desc = "Toggle Xcode test status" })
  create("XcodeRunAllTests", function()
    if test_explorer.is_open() then
      test_explorer.run_all()
    else
      test.all()
    end
  end, { desc = "Run all Xcode tests" })
  create("XcodeRunSomeTests", function(args)
    local value = command_args.value(args)
    if value == "" then
      if test_explorer.is_open() then
        test_explorer.run_selected()
      else
        test_explorer.open()
      end
      return
    end
    test.some(value)
  end, { nargs = "?", complete = test.complete, desc = "Run selected Xcode tests" })
  create("XcodeRunSelectedTests", function()
    if test_explorer.is_open() then
      test_explorer.run_selected()
    else
      test_explorer.open()
    end
  end, { desc = "Run selected Xcode tests" })
  create("XcodeRepeatLastTest", function()
    test.repeat_last()
  end, {
    desc = "Repeat the last Xcode test run",
  })
  create("XcodeSearchTests", function(args)
    test.show_search(command_args.value(args))
  end, { nargs = "?", complete = test.complete, desc = "Search the cached Xcode test list" })
  create("XcodeRunTestAtCursor", function()
    test.at_cursor()
  end, { desc = "Run the Xcode test at the cursor" })
end

return M
