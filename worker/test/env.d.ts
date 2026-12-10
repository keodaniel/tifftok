declare namespace Cloudflare {
  interface Env {
    DB: D1Database;
    BUCKET: R2Bucket;
    WORKER_TOKEN: string;
    PART_SIZE: string;
    MIGRATIONS: import("cloudflare:test").D1Migration[];
  }
}
