"use client";

import { useMemo } from "react";
import { fetchProjectTypes } from "./data";
import { useQuery } from "./hooks";
import { PROJECT_TYPES } from "./types";

/**
 * Tipos de projeto para formulários e filtros.
 * - all: todos (inclusive desativados) — para filtros de listagem
 * - forSelect(current): ativos + o tipo atual do projeto (mesmo se desativado)
 * Se a tabela ainda não existir no banco, usa a lista inicial.
 */
export function useProjectTypes() {
  const { data } = useQuery(async () => {
    try {
      return await fetchProjectTypes();
    } catch {
      return null;
    }
  });
  return useMemo(() => {
    const rows = data;
    const all: string[] = rows ? rows.map((r) => r.name) : [...PROJECT_TYPES];
    const active: string[] = rows ? rows.filter((r) => r.active).map((r) => r.name) : [...PROJECT_TYPES];
    const forSelect = (current?: string | null) => (current && !active.includes(current) ? [...active, current] : active);
    return { all, active, forSelect };
  }, [data]);
}
