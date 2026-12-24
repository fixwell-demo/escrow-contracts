import { createContext, useContext } from 'react';
import type { Deployment } from './setup.ts';

export const DeploymentContext = createContext<Deployment | null>(null);

export function useDeployment(): Deployment {
  const deployment = useContext(DeploymentContext);
  if (!deployment) throw new Error('No deployment in context');
  return deployment;
}
