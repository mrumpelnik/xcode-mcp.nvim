local ctx = {}

ctx.xcode = require("xcode")
ctx.build = require("xcode.build")
ctx.build_server = require("xcode.build.server")
ctx.clean = require("xcode.build.clean")
ctx.repair = require("xcode.build.repair")
ctx.destination = require("xcode.project.destination")
ctx.quickfix = require("xcode.ui.quickfix")
ctx.scheme = require("xcode.project.scheme")
ctx.state = require("xcode.state")
ctx.status = require("xcode.ui.status")
ctx.test = require("xcode.testing.test")
ctx.test_context = require("xcode.testing.context")
ctx.test_cursor = require("xcode.testing.cursor")
ctx.test_explorer = require("xcode.test_explorer")
ctx.test_plans = require("xcode.testing.plans")
ctx.targets = require("xcode.project.targets")
ctx.workspace = require("xcode.project.workspace")
ctx.mcp = require("xcode.mcp")
ctx.preview = require("xcode.runtime.preview")
ctx.config = require("xcode.config")
ctx.scratch = require("xcode.ui.scratch")
ctx.startup = require("xcode.startup")
ctx.dap_adapter = require("xcode.dap.adapter")
ctx.dap_events = require("xcode.dap.events")
ctx.dap_session = require("xcode.dap.session")
ctx.dap_target = require("xcode.dap.target")

function ctx.equal(actual, expected, message)
  local detail = ": expected " .. vim.inspect(expected) .. ", got " .. vim.inspect(actual)
  assert(actual == expected, (message or "values differ") .. detail)
end

function ctx.wait_for(predicate)
  assert(vim.wait(1000, predicate, 10), "timed out waiting for MCP callback")
end

ctx.fixture = vim.fn.tempname()
ctx.root = ctx.fixture .. "/App"
ctx.source = ctx.root .. "/Sources/ContentView.swift"
ctx.cursor_source = ctx.root .. "/Tests/ExampleTests.swift"
ctx.project = ctx.root .. "/App.xcodeproj"
ctx.workspace_path = ctx.fixture .. "/App.xcworkspace"
ctx.xcode_temp = ctx.fixture .. "/Build"
local action_artifact_id = vim.fn.fnamemodify(ctx.fixture, ":t")
ctx.action_artifact_root = vim.fs.joinpath(vim.env.TMPDIR, "ActionArtifacts", "xcode-mcp.nvim-" .. action_artifact_id)
ctx.test_list_path =
  vim.fs.joinpath(ctx.action_artifact_root, "GetTestList", "43779530-F825-4CC1-A841-3EFBF9A987BD.txt")
ctx.full_test_list_path =
  vim.fs.joinpath(ctx.action_artifact_root, "GetTestList", "8C4B34A5-68A3-46AB-9B42-30E2CC6CBF13.txt")
ctx.full_summary_path =
  vim.fs.joinpath(ctx.action_artifact_root, "RunAllTests", "E8A5B0E2-5E55-4EB1-94F4-CF54D6B3F8E0.txt")
ctx.human_summary_path =
  vim.fs.joinpath(ctx.action_artifact_root, "RunAllTests", "B2D6A6C7-BF45-4D5C-BB8A-09DD1B8C1D6B.txt")
ctx.full_scheme_list_path =
  vim.fs.joinpath(ctx.action_artifact_root, "XcodeListSchemes", "C9D8F6E1-4A35-4D5F-8F25-1F7C0D8B35F4.txt")
ctx.full_destination_list_path =
  vim.fs.joinpath(ctx.action_artifact_root, "XcodeListRunDestinations", "4E2D4A8C-1B5F-4C92-9C1E-6B2B7C4F8A10.txt")
ctx.full_test_plan_list_path =
  vim.fs.joinpath(ctx.action_artifact_root, "XcodeListTestPlans", "B4A6F9D2-8C31-4F62-A8E4-0C5B7D9F1A23.txt")
ctx.full_target_list_path =
  vim.fs.joinpath(ctx.action_artifact_root, "XcodeListTargets", "D7B3E5A1-6C92-4F48-B0D6-2A8E9C1F4B57.txt")
vim.fn.mkdir(ctx.root .. "/Sources", "p")
vim.fn.mkdir(ctx.root .. "/Tests", "p")
vim.fn.mkdir(ctx.project .. "/project.xcworkspace", "p")
vim.fn.mkdir(ctx.workspace_path, "p")
vim.fn.mkdir(ctx.xcode_temp, "p")
vim.fn.mkdir(vim.fs.dirname(ctx.test_list_path), "p")
vim.fn.mkdir(vim.fs.dirname(ctx.full_summary_path), "p")
vim.fn.mkdir(vim.fs.dirname(ctx.full_scheme_list_path), "p")
vim.fn.mkdir(vim.fs.dirname(ctx.full_destination_list_path), "p")
vim.fn.mkdir(vim.fs.dirname(ctx.full_test_plan_list_path), "p")
vim.fn.mkdir(vim.fs.dirname(ctx.full_target_list_path), "p")
vim.fn.writefile({
  "struct ContentView {",
  '  var phase: String = "inactive"',
  "}",
}, ctx.source)
vim.fn.writefile({
  "import XCTest",
  "",
  "final class ExampleTests: XCTestCase {",
  "",
  "  func testOne() {",
  "    XCTAssertTrue(true)",
  "  }",
  "",
  "  func testTwo() {",
  "    XCTAssertTrue(true)",
  "  }",
  "}",
}, ctx.cursor_source)
vim.fn.writefile({
  "TEST_TARGET: Tests",
  "TEST_IDENTIFIER: Tests/testOne",
  "TEST_FILE_PATH: " .. ctx.source,
  "TEST_LINE_NUMBER: 23",
  "TEST_TARGET: Tests",
  "TEST_IDENTIFIER: Tests/testTwo",
  "TEST_FILE_PATH: " .. ctx.source,
  "TEST_LINE_NUMBER: 38",
  "TEST_TARGET: OtherTests",
  "TEST_IDENTIFIER: OtherTests/testThree",
  "TEST_FILE_PATH: " .. ctx.cursor_source,
  "TEST_LINE_NUMBER: 5",
}, ctx.full_test_list_path)
vim.fn.writefile({
  "TEST_TARGET: Tests",
  "TEST_IDENTIFIER: Tests/testOne",
  "TEST_FILE_PATH: " .. ctx.source,
  "TEST_LINE_NUMBER: 23",
  "TEST_TARGET: Tests",
  "TEST_IDENTIFIER: Tests/testTwo",
  "TEST_FILE_PATH: " .. ctx.source,
  "TEST_LINE_NUMBER: 38",
}, ctx.test_list_path)
vim.fn.writefile({
  "================================================================================",
  "SCHEME LIST",
  "================================================================================",
  "SCHEME_INDEX: 1/3",
  "SCHEME_NAME: App",
  "DISAMBIGUATED_NAME: App",
  "IS_ACTIVE: true",
  "SCHEME_INDEX: 2/3",
  "SCHEME_NAME: Tests",
  "DISAMBIGUATED_NAME: Tests",
  "IS_ACTIVE: false",
  "SCHEME_INDEX: 3/3",
  "SCHEME_NAME: Support",
  "DISAMBIGUATED_NAME: Support",
  "IS_ACTIVE: false",
}, ctx.full_scheme_list_path)
vim.fn.writefile({
  "RUN DESTINATION LIST",
  "DESTINATION_INDEX: 1/3",
  "DISPLAY_TITLE: iPhone 17 Pro",
  "GROUP: Simulators",
  "IS_ACTIVE: true",
  "IS_ELIGIBLE: true",
  "DESTINATION_INDEX: 2/3",
  "DISPLAY_TITLE: My Mac",
  "GROUP: Devices",
  "IS_ACTIVE: false",
  "IS_ELIGIBLE: true",
  "DESTINATION_INDEX: 3/3",
  "DISPLAY_TITLE: Apple TV",
  "GROUP: Simulators",
  "IS_ACTIVE: false",
  "IS_ELIGIBLE: true",
}, ctx.full_destination_list_path)
vim.fn.writefile({
  "TEST PLAN LIST",
  "TEST_PLAN_INDEX: 1/2",
  "TEST_PLAN_NAME: AppTests",
  "TEST_PLAN_PATH: AppTests.xctestplan",
  "TEST_PLAN_INDEX: 2/2",
  "TEST_PLAN_NAME: SmokeTests",
  "TEST_PLAN_PATH: SmokeTests.xctestplan",
}, ctx.full_test_plan_list_path)
vim.fn.writefile({
  "TARGET LIST",
  "TARGET_INDEX: 1/3",
  "TARGET_NAME: App",
  "TARGET_TYPE: application",
  "TARGET_INDEX: 2/3",
  "TARGET_NAME: Tests",
  "TARGET_TYPE: unit-test",
  "TARGET_INDEX: 3/3",
  "TARGET_NAME: Support",
  "TARGET_TYPE: framework",
}, ctx.full_target_list_path)
vim.fn.writefile({
  "TEST_TARGET: Tests",
  "TEST_IDENTIFIER: Tests/testOne",
  "TEST_STATE: passed",
  "TEST_TARGET: Tests",
  "TEST_IDENTIFIER: Tests/testTwo",
  "TEST_STATE: notRun",
}, ctx.full_summary_path)
vim.fn.writefile({
  "Test Suite 'Tests' started",
  "Test Case 'Tests.testOne' passed",
  "Test Case 'Tests.testTwo' passed",
  "Test Suite 'Tests' passed",
}, ctx.human_summary_path)

ctx.flags = {
  test_build_error = false,
  partial_test_run = false,
  full_test_summary = false,
  human_readable_summary = false,
  workspace_list_error = false,
  active_test_plan = "AppTests",
  cursor_test_list = false,
  cursor_test_list_without_lines = false,
}
ctx.calls = {}

function ctx.call_count(name)
  local count = 0
  for _, call in ipairs(ctx.calls) do
    if call.name == name then
      count = count + 1
    end
  end
  return count
end

function ctx.response(name)
  local flags = ctx.flags
  if name == "XcodeListWorkspaces" then
    return {
      message = "workspace-test: "
        .. ctx.workspace_path
        .. "\nactiveScheme: App\nactiveDestinationDisplayTitle: iPhone 17 Pro",
    }
  elseif name == "XcodeListSchemes" then
    return {
      activeSchemeName = "App",
      activeDestinationDisplayTitle = "iPhone 17 Pro",
      schemes = {
        { name = "App", disambiguatedName = "App", isActive = true },
        { name = "Tests", disambiguatedName = "Tests" },
      },
    }
  elseif name == "XcodeSwitchScheme" then
    return { activeSchemeName = "Tests", activeDestinationDisplayTitle = "iPhone 17 Pro" }
  elseif name == "XcodeListTestPlans" then
    return {
      usesTestPlans = true,
      activeTestPlanName = flags.active_test_plan,
      testPlans = {
        { name = "AppTests", path = ctx.fixture .. "/AppTests.xctestplan" },
        { name = "SmokeTests", path = ctx.fixture .. "/SmokeTests.xctestplan" },
      },
    }
  elseif name == "XcodeSwitchTestPlan" then
    flags.active_test_plan = "SmokeTests"
    return { activeTestPlanName = flags.active_test_plan }
  elseif name == "XcodeListRunDestinations" then
    return {
      activeDestinationDisplayTitle = "iPhone 17 Pro",
      activeSchemeName = "App",
      destinations = {
        { displayTitle = "iPhone 17 Pro", group = "Simulators", isActive = true },
        { displayTitle = "My Mac", group = "Build" },
      },
    }
  elseif name == "XcodeListTargets" then
    return { targets = { { targetName = "App", targetType = "application" } } }
  elseif name == "GetTargetBuildSettings" then
    return {
      buildSettings = {
        { macroName = "SWIFT_VERSION", evaluatedValue = "6.0" },
        { macroName = "PRODUCT_NAME", evaluatedValue = "App" },
      },
    }
  elseif name == "UpdateTargetBuildSetting" then
    return { updated = true }
  elseif name == "GetFileCompilerFlags" then
    return { compilerFlags = "-DDEBUG" }
  elseif name == "UpdateFileCompilerFlags" then
    return { updated = true }
  elseif name == "XcodeSwitchRunDestination" then
    return { activeDestinationDisplayTitle = "My Mac", activeSchemeName = "Tests" }
  elseif name == "BuildProject" then
    return {
      buildResult = "Build Failed",
      errors = {
        { filePath = ctx.source, lineNumber = 7, classification = "error", message = "first build error" },
        { filePath = ctx.source, lineNumber = 8, classification = "error", message = "second build error" },
      },
    }
  elseif name == "GetBuildLog" then
    return {
      buildLogEntries = {
        {
          buildTask = "SwiftCompile",
          emittedIssues = {
            { path = ctx.source, line = 7, severity = "error", message = "first build error" },
            { path = ctx.source, line = 8, severity = "error", message = "second build error" },
            { path = ctx.source, line = 9, severity = "warning", message = "build warning" },
          },
        },
      },
      buildResult = "Build failed",
      buildIsRunning = false,
      truncated = false,
      totalFound = 3,
    }
  elseif name == "RunProject" then
    return {
      runResult = "Run succeeded",
      buildErrors = {},
      fullLogPath = ctx.fixture .. "/run.log",
      launchSessionReference = "launch-test",
      processIdentifier = 9000,
    }
  elseif name == "StopProject" then
    return { stopResult = "Stopped" }
  elseif name == "GetConsoleOutput" then
    return {
      units = {
        { content = "hello", kind = "stdout", timestamp = "10:00:00" },
        { content = "world", kind = "stdout", timestamp = "10:00:01" },
      },
      totalCount = 2,
      truncated = false,
    }
  elseif name == "GetTestList" then
    local test_file = flags.cursor_test_list and ctx.cursor_source or ctx.source
    local test_items = {
      {
        targetName = "Tests",
        testIdentifier = "Tests/testOne",
        filePath = test_file,
      },
      {
        targetName = "Tests",
        testIdentifier = "Tests/testTwo",
        filePath = test_file,
      },
    }
    if not flags.cursor_test_list or not flags.cursor_test_list_without_lines then
      test_items[1].lineNumber = flags.cursor_test_list and 5 or 23
      test_items[2].lineNumber = flags.cursor_test_list and 9 or 38
    end
    return {
      schemeName = "Tests",
      activeTestPlanName = flags.active_test_plan,
      tests = test_items,
      fullTestListPath = not flags.cursor_test_list and ctx.test_list_path or nil,
    }
  elseif name == "RunAllTests" then
    if flags.test_build_error then
      return {
        isError = true,
        content = {
          { type = "text", text = '{"type":"error","data":"Build action failed. Inspect build logs."}' },
        },
      }
    end
    if flags.partial_test_run then
      return {
        counts = { total = 2, passed = 1, failed = 0, skipped = 0, expectedFailures = 0, notRun = 1 },
        results = {
          {
            targetName = "Tests",
            identifier = "Tests/testOne",
            displayName = "testOne",
            state = "passed",
            errorMessages = {},
          },
        },
      }
    end
    local result = {
      counts = { total = 2, passed = 1, failed = 1, skipped = 0, expectedFailures = 0, notRun = 0 },
      results = {
        {
          targetName = "Tests",
          identifier = "Tests/testOne",
          displayName = "testOne",
          state = "passed",
          errorMessages = {},
        },
        {
          targetName = "Tests",
          identifier = "Tests/testTwo",
          displayName = "testTwo",
          state = "failed",
          errorMessages = { ctx.source .. ":38 XCTest failure: XCTAssertEqual failed" },
        },
      },
      xcresultBundlePath = ctx.fixture .. "/Results.xcresult",
    }
    if flags.full_test_summary then
      result.fullSummaryPath = flags.human_readable_summary and ctx.human_summary_path or ctx.full_summary_path
    end
    if flags.human_readable_summary then
      result.counts = { total = 2, passed = 2, failed = 0, skipped = 0, expectedFailures = 0, notRun = 0 }
      result.results[2].state = "passed"
      result.results[2].errorMessages = {}
    end
    return result
  elseif name == "RunSomeTests" then
    return {
      counts = { total = 1, passed = 1, failed = 0, skipped = 0, expectedFailures = 0, notRun = 0 },
      results = {
        {
          targetName = "Tests",
          identifier = "Tests/testOne",
          displayName = "testOne",
          state = "passed",
          errorMessages = {},
        },
      },
    }
  elseif name == "RenderPreview" then
    return {
      previewSnapshotPath = ctx.xcode_temp .. "/preview.png",
      supportedPreviewVariantOverrides = {
        ["Color Scheme"] = { "Light Appearance", "Dark Appearance" },
        Orientation = { "Portrait", "Landscape Left", "Landscape Right" },
      },
    }
  elseif name == "XcodeRefreshCodeIssuesInFile" then
    return { content = ctx.source .. ":2: warning: live code issue" }
  elseif name == "DeviceInteractionStartWorkspaceSession" or name == "DeviceInteractionStartSession" then
    return { interactionSessionKey = "device-session" }
  elseif name == "DeviceInteractionInstallAndRun" then
    return { interactionSessionKey = "device-session", running = true }
  elseif name == "DeviceInteractionSynthesize" then
    return {
      interactionSessionKey = "device-session",
      screenshotPath = ctx.fixture .. "/device.png",
      thumbnailScreenshotPath = ctx.fixture .. "/thumbnail.png",
      hierarchyPath = ctx.fixture .. "/hierarchy.json",
      logsPath = ctx.fixture .. "/device.log",
      applicationState = "running",
    }
  elseif name == "DeviceInteractionEndSession" then
    return { ended = true }
  end
  return {}
end

ctx.transport = {
  capabilities = {},
  call = function(name, args, callback)
    table.insert(ctx.calls, { name = name, args = args })
    if name == "XcodeListWorkspaces" and ctx.flags.workspace_list_error then
      callback(nil, { message = "MCP unavailable" })
      return
    end
    callback(ctx.response(name), nil)
  end,
}

function ctx.setup_transport()
  ctx.xcode.setup({
    mcp = ctx.transport,
    notify = false,
    quickfix = { open_on_error = false },
    build_server = { enabled = false },
  })
end

function ctx.cleanup()
  vim.fn.delete(ctx.fixture, "rf")
  vim.fn.delete(ctx.action_artifact_root, "rf")
end

return ctx
