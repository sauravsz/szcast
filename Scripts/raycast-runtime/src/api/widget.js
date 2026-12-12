// Widget.* API surface and Raycast 2.16 widget template validation/clamping rules.

import { Children, createElement as h, isValidElement } from "react";
import { SLOT_TYPE } from "../reconciler.js";
import { log } from "../host.js";

const MAX_ITEMS = 12;
const MAX_POINTS = 120;

function slot(name, element, single = true) {
  if (element === undefined || element === null || element === false) return null;
  return h(SLOT_TYPE, { key: `__slot_${name}`, name, single }, element);
}

function toTimestamp(value) {
  if (value === undefined || value === null) return undefined;
  if (value instanceof Date) {
    const ms = value.getTime();
    return Number.isFinite(ms) ? ms : undefined;
  }
  if (typeof value === "number" && Number.isFinite(value)) return value;
  return undefined;
}

function assertBooleanLoading(isLoading, componentName) {
  if (typeof isLoading !== "boolean") {
    throw new Error(`${componentName} requires an \`isLoading\` boolean prop.`);
  }
}

function assertRequiredString(value, propName, componentName) {
  if (typeof value !== "string") {
    throw new Error(`${componentName} requires a \`${propName}\` string prop.`);
  }
}

function splitEmptyStateAndItems(children, itemTypeName, templateName) {
  let emptyState = null;
  const items = [];

  const visit = (child) => {
    if (child === null || child === undefined || typeof child === "boolean") return;
    if (Array.isArray(child)) {
      for (const nested of child) visit(nested);
      return;
    }
    if (!isValidElement(child)) return;
    if (child.type === WidgetEmptyState) {
      emptyState = child;
      return;
    }
    if (child.type?._widgetItemType === itemTypeName) {
      items.push(child);
      return;
    }
    // Flatten React Fragments cleanly.
    if (child.props && "children" in child.props && typeof child.type === "symbol") {
      Children.forEach(child.props.children, visit);
      return;
    }
    items.push(child);
  };

  Children.forEach(children, visit);

  if (items.length > MAX_ITEMS) {
    log("warn", [`${templateName}: received ${items.length} items; showing the first ${MAX_ITEMS}.`]);
  }
  const capped = items.slice(0, MAX_ITEMS);

  // Validate unique item IDs when items declare actions.
  const seenIds = new Set();
  for (const item of capped) {
    const itemProps = item.props ?? {};
    const id = itemProps.id;
    if (id !== undefined && id !== null) {
      if (typeof id !== "string" || id.length === 0) {
        throw new Error(`${itemTypeName} \`id\` must be a non-empty string.`);
      }
      if (seenIds.has(id)) {
        throw new Error(`${templateName} has duplicate item id "${id}". Item IDs must be unique.`);
      }
      seenIds.add(id);
    } else if (itemProps.actions) {
      throw new Error(`${itemTypeName} with \`actions\` requires a unique \`id\` prop.`);
    }
  }

  return { emptyState, items: capped };
}

function normalizeGaugeFraction(fraction, itemName) {
  if (fraction === undefined || fraction === null) return undefined;
  if (typeof fraction !== "number" || Number.isNaN(fraction) || !Number.isFinite(fraction)) {
    log("warn", [`${itemName}: ignoring invalid NaN/non-finite fraction.`]);
    return undefined;
  }
  if (fraction < 0 || fraction > 1) {
    log("warn", [`${itemName}: clamping fraction ${fraction} to [0, 1].`]);
    return Math.min(1, Math.max(0, fraction));
  }
  return fraction;
}

function normalizeChartPoints(rawPoints) {
  if (!Array.isArray(rawPoints)) {
    throw new Error("Widget.Charts.Item requires a `points` array.");
  }
  if (rawPoints.length === 0) return { timed: false, points: [] };

  const firstValid = rawPoints.find((p) => p !== null && p !== undefined);
  const isTimed = typeof firstValid === "object" && firstValid !== null && "time" in firstValid;

  if (!isTimed) {
    const clean = [];
    for (const value of rawPoints) {
      if (value === null) {
        clean.push(null);
      } else if (typeof value === "number" && Number.isFinite(value)) {
        clean.push(value);
      } else {
        log("warn", ["Widget.Charts.Item: omitting NaN/Infinity point."]);
      }
    }
    if (clean.length > MAX_POINTS) {
      log("warn", [`Widget.Charts.Item: keeping last ${MAX_POINTS} points.`]);
      return { timed: false, points: clean.slice(-MAX_POINTS) };
    }
    return { timed: false, points: clean };
  }

  const timed = [];
  for (const pt of rawPoints) {
    if (!pt || typeof pt !== "object") continue;
    const t = toTimestamp(pt.time);
    if (t === undefined) continue;
    if (pt.value === null) {
      timed.push({ time: t, value: null });
    } else if (typeof pt.value === "number" && Number.isFinite(pt.value)) {
      timed.push({ time: t, value: pt.value });
    } else {
      log("warn", ["Widget.Charts.Item: omitting NaN/Infinity timed value."]);
    }
  }
  timed.sort((a, b) => a.time - b.time);

  if (timed.length <= MAX_POINTS) {
    return { timed: true, points: timed };
  }

  // Thin timed points across buckets while preserving local min and max per stretch.
  const buckets = Math.floor(MAX_POINTS / 2);
  const step = timed.length / buckets;
  const thinned = [];
  for (let b = 0; b < buckets; b++) {
    const startIdx = Math.floor(b * step);
    const endIdx = Math.min(timed.length, Math.floor((b + 1) * step));
    const slice = timed.slice(startIdx, endIdx);
    const numeric = slice.filter((p) => p.value !== null);
    if (numeric.length === 0) {
      if (slice.length > 0) thinned.push(slice[0]);
      continue;
    }
    let minPt = numeric[0];
    let maxPt = numeric[0];
    for (const p of numeric) {
      if (p.value < minPt.value) minPt = p;
      if (p.value > maxPt.value) maxPt = p;
    }
    if (minPt === maxPt) {
      thinned.push(minPt);
    } else if (minPt.time <= maxPt.time) {
      thinned.push(minPt, maxPt);
    } else {
      thinned.push(maxPt, minPt);
    }
  }
  return { timed: true, points: thinned.slice(0, MAX_POINTS) };
}

function WidgetEmptyState(props) {
  assertRequiredString(props.title, "title", "Widget.EmptyState");
  return h("Widget.EmptyState", {
    title: props.title,
    subtitle: props.subtitle,
  });
}

function WidgetCharts(props) {
  assertBooleanLoading(props.isLoading, "Widget.Charts");
  const { emptyState, items } = splitEmptyStateAndItems(
    props.children,
    "Widget.Charts.Item",
    "Widget.Charts",
  );
  return h(
    "Widget.Charts",
    { isLoading: props.isLoading },
    slot("actions", props.actions),
    slot("emptyState", emptyState),
    items,
  );
}

function WidgetChartsItem(props) {
  assertRequiredString(props.title, "title", "Widget.Charts.Item");
  const normalized = normalizeChartPoints(props.points);

  let min = typeof props.min === "number" && Number.isFinite(props.min) ? props.min : undefined;
  let max = typeof props.max === "number" && Number.isFinite(props.max) ? props.max : undefined;
  if (min !== undefined && max !== undefined && min >= max) {
    log("warn", ["Widget.Charts.Item: omitting `min` and `max` because `min` >= `max`."]);
    min = undefined;
    max = undefined;
  }

  let start = toTimestamp(props.start);
  let end = toTimestamp(props.end);
  if (!normalized.timed) {
    if (start !== undefined || end !== undefined) {
      log("warn", ["Widget.Charts.Item: omitting `start`/`end` for plain number points."]);
    }
    start = undefined;
    end = undefined;
  } else if (start !== undefined && end !== undefined && start >= end) {
    log("warn", ["Widget.Charts.Item: omitting `start` and `end` because `start` >= `end`."]);
    start = undefined;
    end = undefined;
  }

  let referenceLine =
    typeof props.referenceLine === "number" && Number.isFinite(props.referenceLine)
      ? props.referenceLine
      : undefined;
  if (referenceLine !== undefined) {
    if ((min !== undefined && referenceLine < min) || (max !== undefined && referenceLine > max)) {
      log("warn", ["Widget.Charts.Item: omitting `referenceLine` outside [min, max]."]);
      referenceLine = undefined;
    }
  }

  return h(
    "Widget.Charts.Item",
    {
      id: props.id,
      title: props.title,
      accessories: props.accessories,
      color: props.color,
      min,
      max,
      referenceLine,
      start,
      end,
      timed: normalized.timed,
      points: normalized.points,
    },
    slot("actions", props.actions),
  );
}
WidgetChartsItem._widgetItemType = "Widget.Charts.Item";
WidgetCharts.Item = WidgetChartsItem;

function WidgetGauges(props) {
  assertBooleanLoading(props.isLoading, "Widget.Gauges");
  const { emptyState, items } = splitEmptyStateAndItems(
    props.children,
    "Widget.Gauges.Item",
    "Widget.Gauges",
  );
  return h(
    "Widget.Gauges",
    {
      isLoading: props.isLoading,
      variant: props.variant ?? WidgetGauges.Variant.Ring,
    },
    slot("actions", props.actions),
    slot("emptyState", emptyState),
    items,
  );
}
WidgetGauges.Variant = Object.freeze({ Ring: "ring", Dial: "dial" });

function WidgetGaugesItem(props) {
  assertRequiredString(props.title, "title", "Widget.Gauges.Item");
  const fraction = normalizeGaugeFraction(props.fraction, "Widget.Gauges.Item");
  return h(
    "Widget.Gauges.Item",
    {
      id: props.id,
      title: props.title,
      subtitle: props.subtitle,
      fraction,
      value: props.value,
      icon: props.icon,
      color: props.color,
      isStale: !!props.isStale,
      tooltip: props.tooltip,
    },
    slot("actions", props.actions),
  );
}
WidgetGaugesItem._widgetItemType = "Widget.Gauges.Item";
WidgetGauges.Item = WidgetGaugesItem;

function WidgetList(props) {
  assertBooleanLoading(props.isLoading, "Widget.List");
  const { emptyState, items } = splitEmptyStateAndItems(
    props.children,
    "Widget.List.Item",
    "Widget.List",
  );
  return h(
    "Widget.List",
    {
      isLoading: props.isLoading,
      layout: props.layout ?? WidgetList.Layout.Tiles,
    },
    slot("actions", props.actions),
    slot("emptyState", emptyState),
    items,
  );
}
WidgetList.Layout = Object.freeze({ Tiles: "tiles", Rows: "rows" });

function WidgetListItem(props) {
  assertRequiredString(props.title, "title", "Widget.List.Item");
  return h(
    "Widget.List.Item",
    {
      id: props.id,
      title: props.title,
      subtitle: props.subtitle,
      icon: props.icon,
      accessories: props.accessories,
    },
    slot("actions", props.actions),
  );
}
WidgetListItem._widgetItemType = "Widget.List.Item";
WidgetList.Item = WidgetListItem;

function WidgetMedia(props) {
  assertBooleanLoading(props.isLoading, "Widget.Media");
  const { emptyState } = splitEmptyStateAndItems(props.children, "Widget.Media.Item", "Widget.Media");
  let media = null;
  if (props.media) {
    assertRequiredString(props.media.title, "media.title", "Widget.Media");
    const observedAt = toTimestamp(props.media.observedAt) ?? Date.now();
    const rawPosition = typeof props.media.position === "number" ? props.media.position : 0;
    media = {
      title: props.media.title,
      artist: props.media.artist,
      artwork: props.media.artwork,
      duration:
        typeof props.media.duration === "number" && props.media.duration > 0
          ? props.media.duration
          : undefined,
      position: Math.max(0, rawPosition),
      observedAt,
      isPlaying: !!props.media.isPlaying,
      appIcon: props.media.appIcon,
    };
  }
  return h(
    "Widget.Media",
    {
      isLoading: props.isLoading,
      media,
      onTogglePlayback: props.onTogglePlayback,
      onNext: props.onNext,
      onPrevious: props.onPrevious,
    },
    slot("actions", props.actions),
    slot("emptyState", emptyState),
  );
}

function WidgetStats(props) {
  assertBooleanLoading(props.isLoading, "Widget.Stats");
  const { emptyState, items } = splitEmptyStateAndItems(
    props.children,
    "Widget.Stats.Item",
    "Widget.Stats",
  );
  return h(
    "Widget.Stats",
    { isLoading: props.isLoading },
    slot("actions", props.actions),
    slot("emptyState", emptyState),
    items,
  );
}

function WidgetStatsItem(props) {
  assertRequiredString(props.title, "title", "Widget.Stats.Item");
  assertRequiredString(props.value, "value", "Widget.Stats.Item");
  const fraction = normalizeGaugeFraction(props.fraction, "Widget.Stats.Item");
  return h(
    "Widget.Stats.Item",
    {
      id: props.id,
      title: props.title,
      value: props.value,
      fraction,
      color: props.color,
      isStale: !!props.isStale,
      tooltip: props.tooltip,
    },
    slot("actions", props.actions),
  );
}
WidgetStatsItem._widgetItemType = "Widget.Stats.Item";
WidgetStats.Item = WidgetStatsItem;

function WidgetStatus(props) {
  assertBooleanLoading(props.isLoading, "Widget.Status");
  assertRequiredString(props.title, "title", "Widget.Status");
  return h(
    "Widget.Status",
    {
      isLoading: props.isLoading,
      title: props.title,
      subtitle: props.subtitle,
    },
    slot("actions", props.actions),
  );
}

function WidgetTimer(props) {
  assertBooleanLoading(props.isLoading, "Widget.Timer");
  assertRequiredString(props.title, "title", "Widget.Timer");
  const { emptyState } = splitEmptyStateAndItems(props.children, "Widget.Timer.Item", "Widget.Timer");
  return h(
    "Widget.Timer",
    {
      isLoading: props.isLoading,
      title: props.title,
      subtitle: props.subtitle,
      endsAt: toTimestamp(props.endsAt),
      startedAt: toTimestamp(props.startedAt),
      duration: typeof props.duration === "number" && props.duration > 0 ? props.duration : undefined,
      pausedAt: toTimestamp(props.pausedAt),
      color: props.color,
    },
    slot("actions", props.actions),
    slot("emptyState", emptyState),
  );
}

export const Widget = {
  Charts: WidgetCharts,
  Gauges: WidgetGauges,
  List: WidgetList,
  Media: WidgetMedia,
  Stats: WidgetStats,
  Status: WidgetStatus,
  Timer: WidgetTimer,
  EmptyState: WidgetEmptyState,
};
