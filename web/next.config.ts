import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // Next 16 blocks cross-origin requests to dev resources (chunks, HMR) by
  // default; allow the ngrok domain so the app works through the tunnel in dev.
  allowedDevOrigins: ["testamentary-unsavorily-thurman.ngrok-free.dev"],
};

export default nextConfig;
