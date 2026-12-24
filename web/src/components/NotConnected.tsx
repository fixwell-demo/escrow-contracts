import { Header } from './Header.tsx';

export function NotConnected({ reason }: { reason: string }) {
  return (
    <>
      <Header />
      <main>
        <section className="card">
          <h2>This demo is not connected to a deployment yet</h2>
          <p>There is no contract to read. Please check back later.</p>
          <p className="hint">Detail: {reason}.</p>
        </section>
      </main>
    </>
  );
}
