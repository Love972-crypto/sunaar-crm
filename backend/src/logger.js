const pino = require('pino');
const { config } = require('./config');

// Day 201 — trace↔log correlation. When an OTel span context is active, stamp its ids on
// every log line so a Grafana Tempo trace links to the VPS/PM2 logs and back. api-only
// (never patches anything); when tracing is off getActiveSpan() is undefined → {}.
// Deliberately NOT gated on the sampled flag: an UNSAMPLED request still gets one shared
// trace_id across all its log lines (log↔log correlation for free — req.id only covers
// pino-http's own lines); a Tempo miss on such an id simply means "not sampled".
let otelApi = null;
try {
  otelApi = require('@opentelemetry/api');
} catch {
  // @opentelemetry/api absent — plain logs.
}
function traceMixin() {
  if (!otelApi) return {};
  const span = otelApi.trace.getActiveSpan();
  if (!span) return {};
  const ctx = span.spanContext();
  if (!ctx || !otelApi.isSpanContextValid(ctx)) return {};
  return { trace_id: ctx.traceId, span_id: ctx.spanId };
}

// Pretty, colorized logs in dev; structured JSON in production.
const logger = pino(
  config.isProd
    ? { level: process.env.LOG_LEVEL || 'info', mixin: traceMixin }
    : {
        level: process.env.LOG_LEVEL || 'debug',
        mixin: traceMixin,
        transport: {
          target: 'pino-pretty',
          options: { colorize: true, translateTime: 'SYS:HH:MM:ss', ignore: 'pid,hostname' },
        },
      }
);

module.exports = logger;
