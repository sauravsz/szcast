import { transformSync } from "esbuild";
import { bootConfig, createHarness } from "./test.mjs";

const wait = (ms = 60) => new Promise((resolve) => setTimeout(resolve, ms));

function compile(source) {
  return transformSync(source, {
    loader: "jsx",
    jsx: "automatic",
    jsxImportSource: "react",
    format: "cjs",
    target: "es2022",
  }).code;
}

function findNode(tree, type) {
  const stack = [...(tree?.children ?? [])];
  while (stack.length) {
    const node = stack.shift();
    if (node.type === type) return node;
    stack.push(...(node.children ?? []));
    for (const value of Object.values(node.props ?? {})) {
      if (value && typeof value === "object" && value.type) stack.push(value);
      else if (Array.isArray(value)) stack.push(...value.filter((entry) => entry && entry.type));
    }
  }
  return undefined;
}

function findNodes(tree, type) {
  const results = [];
  const stack = [...(tree?.children ?? [])];
  while (stack.length) {
    const node = stack.shift();
    if (node.type === type) results.push(node);
    stack.push(...(node.children ?? []));
    for (const value of Object.values(node.props ?? {})) {
      if (value && typeof value === "object" && value.type) stack.push(value);
      else if (Array.isArray(value)) stack.push(...value.filter((entry) => entry && entry.type));
    }
  }
  return results;
}

export async function runWidgetFixtures(check) {
  console.log("\n▶ Widget Templates & Validation");

  {
    const harness = createHarness();
    harness.boot(bootConfig());
    const points = Array.from({ length: 180 }, (_, idx) => ({
      time: new Date(1_700_000_000_000 + idx * 60_000),
      value: idx === 90 ? 999 : idx % 10,
    }));
    const src = `
      import { Widget, ActionPanel, Action, Icon } from "@raycast/api";
      export default function MyWidget() {
        const pts = ${JSON.stringify(points)}.map((p) => ({ time: new Date(p.time), value: p.value }));
        return (
          <Widget.Charts isLoading={false} actions={<ActionPanel><Action title="Root Action" onAction={() => {}} /></ActionPanel>}>
            <Widget.Charts.Item id="cpu" title="CPU" points={pts} min={0} max={1000} referenceLine={500} />
            <Widget.Charts.Item id="bad" title="Bad" points={[1, 2, 3]} min={50} max={10} />
          </Widget.Charts>
        );
      }
    `;
    harness.start("w1", compile(src), "/fixtures/widget.js", "/fixtures", "widget", { launchProps: { launchType: "background" } });
    await wait();
    const tree = harness.state.trees.at(-1);
    const root = findNode(tree, "Widget.Charts");
    const items = findNodes(tree, "Widget.Charts.Item");
    check("Widget.Charts serializes", Boolean(root) && items.length === 2);
    check("Widget.Charts thins >120 timed points preserving extrema",
      items[0].props.points.length <= 120 && items[0].props.points.some((p) => p.value === 999));
    check("Widget.Charts omits invalid min>=max", items[1].props.min === undefined && items[1].props.max === undefined);
    harness.stop("w1");
  }

  {
    const harness = createHarness();
    harness.boot(bootConfig());
    const src = `
      import { Widget, ActionPanel, Action } from "@raycast/api";
      export default function GaugeWidget() {
        return (
          <Widget.Gauges isLoading={false} variant={Widget.Gauges.Variant.Dial}>
            {Array.from({ length: 15 }, (_, i) => (
              <Widget.Gauges.Item
                key={i}
                id={"g" + i}
                title={"Metric " + i}
                fraction={i === 0 ? 1.8 : i === 1 ? -0.4 : 0.5}
                value={(i * 10) + "%"}
              />
            ))}
          </Widget.Gauges>
        );
      }
    `;
    harness.start("w2", compile(src), "/fixtures/gauge.js", "/fixtures", "widget", {});
    await wait();
    const tree = harness.state.trees.at(-1);
    const root = findNode(tree, "Widget.Gauges");
    const items = findNodes(tree, "Widget.Gauges.Item");
    check("Widget.Gauges caps to 12 items", root?.props.variant === "dial" && items.length === 12);
    check("Widget.Gauges clamps out-of-range fractions", items[0].props.fraction === 1 && items[1].props.fraction === 0);
    harness.stop("w2");
  }

  {
    const harness = createHarness();
    harness.boot(bootConfig());
    const src = `
      import { Widget } from "@raycast/api";
      export default function Empty() {
        return (
          <Widget.List isLoading={false} layout={Widget.List.Layout.Rows}>
            <Widget.EmptyState title="Nothing yet" subtitle="Add a shortcut" />
          </Widget.List>
        );
      }
    `;
    harness.start("w3", compile(src), "/fixtures/list.js", "/fixtures", "widget", {});
    await wait();
    const root = findNode(harness.state.trees.at(-1), "Widget.List");
    check("Widget.List preserves emptyState slot", root?.props.layout === "rows" && root?.props.emptyState?.props?.title === "Nothing yet");
    harness.stop("w3");
  }

  {
    const harness = createHarness();
    harness.boot(bootConfig());
    const dupSrc = `
      import { Widget, ActionPanel, Action } from "@raycast/api";
      export default function Dup() {
        return (
          <Widget.Stats isLoading={false}>
            <Widget.Stats.Item id="same" title="A" value="1" />
            <Widget.Stats.Item id="same" title="B" value="2" />
          </Widget.Stats>
        );
      }
    `;
    harness.start("w4", compile(dupSrc), "/fixtures/dup.js", "/fixtures", "widget", {});
    await wait();
    check("Duplicate widget item id fails", harness.state.failures.some((m) => m.includes("duplicate item id")));
    harness.stop("w4");
  }

  {
    const harness = createHarness();
    harness.boot(bootConfig());
    const missingIdSrc = `
      import { Widget, ActionPanel, Action } from "@raycast/api";
      export default function MissingId() {
        return (
          <Widget.List isLoading={false}>
            <Widget.List.Item title="Row" actions={<ActionPanel><Action title="Go" onAction={() => {}} /></ActionPanel>} />
          </Widget.List>
        );
      }
    `;
    harness.start("w5", compile(missingIdSrc), "/fixtures/missing.js", "/fixtures", "widget", {});
    await wait();
    check("Widget item with actions requires id", harness.state.failures.some((m) => m.includes("requires a unique `id`")));
    harness.stop("w5");
  }

  {
    const harness = createHarness();
    harness.boot(bootConfig());
    const guardSrc = `
      import { Widget, ActionPanel, Action, showToast, showHUD, updateCommandMetadata } from "@raycast/api";
      import { useEffect } from "react";
      export default function Guarded() {
        useEffect(() => {
          globalThis.updateMetaErr = null;
          updateCommandMetadata({ subtitle: "hi" }).catch((err) => {
            globalThis.updateMetaErr = String(err?.message ?? err);
          });
          globalThis.showToastBlocked = false;
          showToast({ title: "Blocked" }).catch(() => {
            globalThis.showToastBlocked = true;
          });
        }, []);
        return (
          <Widget.Status
            isLoading={false}
            title="OK"
            actions={
              <ActionPanel>
                <Action title="Allowed" onAction={async () => {
                  await showHUD("Inside action");
                  globalThis.actionHudOk = true;
                }} />
              </ActionPanel>
            }
          />
        );
      }
    `;
    harness.start("w6", compile(guardSrc), "/fixtures/guard.js", "/fixtures", "widget", {
      environment: { extensionTitle: "TestWidget" },
    });
    await wait();
    check("showToast blocked outside widget action", harness.call("globalThis.showToastBlocked") === true);
    check("updateCommandMetadata rejected in widgets", String(harness.call("globalThis.updateMetaErr") ?? "").includes("not available in widgets"));
    const action = findNode(harness.state.trees.at(-1), "Action");
    harness.dispatch("w6", action.props.onAction.$fn, []);
    await wait();
    check("showHUD allowed inside dispatched widget action", harness.call("globalThis.actionHudOk") === true && harness.state.failures.length === 0);
    harness.call('__szcast.stop("w6")');
    await wait();

    // Verify widget guard resets when widget stops so normal view command works.
    const cmdSrc = `
      import { List, ActionPanel, Action, Detail, showToast } from "@raycast/api";
      import { useEffect } from "react";
      export default function Cmd() {
        useEffect(() => { showToast({ title: "Allowed" }); }, []);
        return <List><List.Item title="One" actions={<ActionPanel><Action.Push title="Push" target={<Detail markdown="hi" />} /></ActionPanel>} /></List>;
      }
    `;
    harness.start("c1", compile(cmdSrc), "/fixtures/cmd.js", "/fixtures", "view", {});
    await wait();
    const viewTree = harness.state.trees.at(-1);
    check(
      "Widget guard resets for subsequent view command",
      harness.state.failures.length === 0 && Boolean(findNode(viewTree, "List")),
      `failures=${JSON.stringify(harness.state.failures)} tree=${JSON.stringify(viewTree)}`,
    );
    harness.stop("c1");
  }

  {
    const harness = createHarness();
    harness.boot(bootConfig());
    const pushSrc = `
      import { Widget, ActionPanel, Action, Detail } from "@raycast/api";
      export default function BadPush() {
        return (
          <Widget.Status
            isLoading={false}
            title="Push"
            actions={<ActionPanel><Action.Push title="Push" target={<Detail markdown="nope" />} /></ActionPanel>}
          />
        );
      }
    `;
    harness.start("w7", compile(pushSrc), "/fixtures/badpush.js", "/fixtures", "widget", {});
    await wait();
    check("Action.Push blocked in widget mode", harness.state.failures.some((m) => m.includes("Action.Push is not supported in widgets")));
    harness.stop("w7");
  }
}
