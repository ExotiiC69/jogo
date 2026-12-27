# 🏝️ Arquipélago

Jogo de estratégia por turnos, em 3D, para telemóvel e browser. Contra bots (4 a 6 jogadores) ou online, com salas, nicknames únicos e ranking.

## 1. Só jogar contra bots (sem servidor)
Basta publicar este repositório no GitHub Pages (Settings → Pages → Source: **GitHub Actions**). O treino, o 3D, o XP, as conquistas e os temas funcionam logo.

## 2. Ligar o online (Supabase, grátis)
1. Cria uma conta em supabase.com e um projeto novo.
2. **SQL Editor** → cola o conteúdo completo de `supabase/schema.sql` → *Run*. Repete este passo quando o esquema SQL mudar.
3. **Authentication → Sign In / Providers**: liga **Anonymous sign-ins** e deixa o **Email** ligado. Para contas instantâneas, desliga **Confirm email** (se ficar ligado, quem se regista tem de confirmar o email primeiro). O login com **Google** é opcional (liga o fornecedor Google e põe o endereço do teu site em *URL Configuration*).
4. **Project Settings → API** → copia o *Project URL* e a chave *anon public*.
5. Abre `config.js` e preenche:
   ```js
   window.ARQ_CONFIG={url:"https://xxxx.supabase.co",key:"a-tua-chave-anon"};
   ```
6. Faz commit/push. O GitHub Pages publica o código do site, mas **não executa alterações SQL**; essas têm de ser aplicadas manualmente no SQL Editor. Depois disso, tens nicknames únicos, salas, procura de partida, regresso à partida, convites, relógio e classificação sazonal.

A chave `anon` é pública por desenho; quem protege os dados são as regras de segurança do `schema.sql` (Row Level Security).

## O que o servidor faz
- **Nickname único:** a reserva usa um caminho único na base de dados, por isso dois utilizadores não podem ficar com o mesmo nickname.
- **Jogadas e relógio:** as jogadas online são guardadas por sequência. Em salas só com humanos, o servidor verifica a fase/turno, fornece um relógio de 90 segundos e resolve um turno expirado com uma ação automática.
- **Aleatoriedade partilhada:** o servidor cria a semente do mapa e sorteia dados e a carta roubada. Os clientes usam a semente para montar o mesmo mapa.
- **Contagem e temporadas:** partidas online concluídas são contadas no servidor após confirmação por maioria; o Ranked exige conta, sala só com humanos e consenso sobre o resultado. O ranking sazonal e as recompensas são calculados no servidor.
- **Contas:** o progresso de conta segue-te para outros dispositivos.

## Limites importantes
- O servidor ainda **não executa um motor completo das regras do jogo**. Os clientes calculam o tabuleiro, as mãos e as ações legais; o servidor ordena movimentos e aplica verificações de fase/turno, mas isso não é proteção completa contra batota.
- A semente do mapa é criada no servidor, mas cada cliente gera o mapa localmente. Para o roubo, o servidor escolhe aleatoriamente entre as opções enviadas pelo cliente; ainda não valida essas opções contra mãos mantidas no servidor.
- A contagem depende da confirmação da maioria. Uma partida contra bots ou sem consenso não conta para desbloquear o Ranked.
- As recompensas de uma temporada encerrada são finalizadas quando o jogo consulta os cosméticos; não há uma tarefa agendada no Supabase.
- O GitHub Pages publica apenas o site. Executa `supabase/schema.sql` manualmente no Supabase sempre que houver alterações ao esquema.
- Para um mundo todo: ativar CAPTCHA/limites de pedidos no Supabase.

## Ficheiros
- `index.html`: o jogo (three.js por CDN).
- `backend.js` + `config.js`: ligação ao Supabase.
- `supabase/schema.sql`: tabelas, regras de segurança e funções do servidor.
- `.github/workflows/pages.yml`: publicação automática.
