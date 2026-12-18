export module leaf;
#ifndef PROVIDER
#error Missing provider definition
#endif
export enum Token { K = 1 };
export int compiled_size() { return sizeof(Token); }
export constexpr int mode = PROVIDER;
#ifdef _REENTRANT
export constexpr int threads = 1;
#else
export constexpr int threads = 0;
#endif
