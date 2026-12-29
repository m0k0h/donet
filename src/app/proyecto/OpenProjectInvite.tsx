"use client";

import { useRouter } from "next/navigation";
import { useEffect } from "react";
import { savePendingProjectInvite } from "@/lib/projectInvite";
import { loadSpace, spacePath } from "@/lib/tasks";

// Guarda la invitación y abre la app en la última sección usada.
export default function OpenProjectInvite() {
  const router = useRouter();
  useEffect(() => {
    const code = new URLSearchParams(window.location.search).get("unirse");
    if (code) savePendingProjectInvite(code.trim().toUpperCase());
    router.replace(spacePath(loadSpace()));
  }, [router]);
  return <div className="min-h-dvh" />;
}
