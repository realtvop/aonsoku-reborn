import { Hono } from "hono";
import type { AppContext } from "../app";

export function serviceRoutes(ctx: AppContext) {
  const app = new Hono();
  app.get("/services", (c) => c.json({ services: ctx.services.list() }));
  app.post("/services/:serviceId/warmup", (c) =>
    c.json(ctx.services.triggerWarmup(c.req.param("serviceId")), 202),
  );
  return app;
}
