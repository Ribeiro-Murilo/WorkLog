# Atividades no WorkLog 0.4.0 para macOS

O painel compara o tempo em primeiro plano com os ciclos do cronômetro. Uma atividade observada nunca cria um apontamento nem entra no faturamento sozinha.

## Começar

1. Abra **Atividades → Configurar monitoramento** no painel ou **Configurações → Atividades**.
2. Em **Monitoramento**, escolha **Observador** para ver estatísticas ou **Assistente** para também receber alertas. O padrão é **Desativado**.
3. Para reconhecer janelas, marque **Identificar a janela em foco**. Clique em **Solicitar acesso…** e autorize o WorkLog em **Ajustes do Sistema → Privacidade e Segurança → Acessibilidade**. Volte ao WorkLog e use **Verificar**.
4. Clique em **Aplicar**. A permissão de Acessibilidade é opcional. Sem ela, a coleta continua por aplicativo e os vínculos que dependem de metadados da janela ficam indisponíveis.

Use **Pausar monitoramento** no painel, no notch ou na barra de menu para interromper a coleta por 15 minutos, 1 hora ou 4 horas. É possível retomar antes. A pausa do monitoramento mantém o cronômetro de trabalho como está.

## Identificar um projeto

Em **Projetos**, abra o cadastro e use **Identificação automática → Adicionar vínculo…**. Salve o projeto. Os vínculos valem apenas neste Mac.

| Vínculo | Exemplo | Quando o WorkLog consegue usá-lo |
|---|---|---|
| Pasta | `~/Repositorios/WorkLog` | A janela informa o caminho da pasta ou de um arquivo dentro dela. Cadastre cada worktree como outra pasta do projeto. |
| Repositório Git | `organizacao/WorkLog` | O navegador informa o endereço em um domínio autorizado do GitHub, GitLab ou Bitbucket. O WorkLog usa os dois primeiros componentes do caminho. |
| Workspace | `WorkLog` | O título de um editor compatível, como o VS Code, contém o nome do workspace. |
| Domínio | `painel.exemplo.com` | A janela informa esse domínio ou um subdomínio. O vínculo também autoriza o registro do domínio cadastrado. |
| Palavra-chave | `WorkLog` | A palavra ou expressão aparece no título da janela. |
| Aplicativo | `Visual Studio Code` | Limita a identificação por título aos aplicativos escolhidos. Abrir o editor, por si só, nunca seleciona um projeto. |

Uma pasta ou repositório correspondente tem prioridade sobre o domínio, seguido das pistas do título. Em caso de empate no nível mais alto, o projeto fica em branco. Projetos arquivados não participam da identificação.

A versão 0.4.0 usa somente os metadados disponibilizados pelo macOS e pelo aplicativo. Nem todos os editores expõem o caminho e nem todos os navegadores informam o domínio da aba. Não há leitura de arquivos Git, extensão de navegador ou extensão do VS Code nesta versão.

## Classificar e excluir atividades

Em **Classificação → Adicionar regra…**, escolha o aplicativo, domínio ou trecho do título. Todos os filtros preenchidos precisam corresponder. Escolha uma categoria e a produtividade separadamente. Por exemplo, use o domínio `youtube.com` e o título contendo `Aula de Swift` para classificar esse contexto como **Mídia** e **Produtivo**.

**Ignorado** tem prioridade e exclui a atividade. Depois vale a regra mais específica e, em caso de empate, a última regra da lista. Sem regra, o WorkLog consulta o catálogo local. Mudanças só afetam novas atividades. Salve a regra e clique em **Aplicar**.

Em **Privacidade**, informe os domínios sem protocolo, porta ou caminho. O histórico guarda apenas o domínio cadastrado na lista de autorizados, em uma regra correspondente ou em um vínculo ativo. **Sites privados** têm prioridade sobre essas autorizações. Se houver exclusões por site e o domínio não estiver disponível, a coleta ignora a janela de um navegador reconhecido. Para excluir todas as janelas de um aplicativo, crie uma regra **Ignorado** apenas para ele.

## Usar os alertas

O modo Assistente aguarda atividade contínua no novo contexto. Os tempos em **Alertas** podem ser alterados.

| Situação | Espera inicial | Opções |
|---|---:|---|
| Cronômetro em outro projeto | 60 s | Trocar desde o horário detectado ou agora |
| Projeto identificado sem cronômetro | 3 min | Iniciar desde o horário detectado ou agora |
| Retorno ao último projeto pausado | 3 min | Retomar agora, preservando a pausa |
| Uso improdutivo com cronômetro ativo | 5 min | Pausar agora ou continuar |

O alerta aparece no notch ou junto à barra de menu por 15 segundos. Quando a confiança é alta, o botão retroativo fica em destaque. **Continuar aqui** e **Ignorar** mantêm o cronômetro e adiam uma nova sugestão equivalente por 15 minutos. **Lembrar mais tarde** limita a espera a 5 minutos. Mudar o cronômetro invalida a sugestão anterior.

## Conferir o dia e corrigir um apontamento

- **Visão geral** mostra tempo monitorado e distribuição por aplicativo e categoria. A produtividade é o tempo produtivo dividido pela soma dos tempos produtivo, neutro e improdutivo. Intervalos inativos, ignorados e sem classificação ficam fora desse cálculo.
- **Linha do tempo** cruza cada atividade com os intervalos de trabalho, preservando as pausas. É possível filtrar por dia, semana ou mês e por aplicativo, projeto identificado, categoria e classificação.
- **Revisar** reúne períodos sem apontamento e divergências. Escolha a linha, confira os horários e o projeto de destino e confirme. Tempo sem apontamento pode incluir lazer. Registre somente o que for trabalho.

Se uma sessão de 2h10 inclui 40 minutos de outro projeto, transferir esses 40 minutos deixa 1h30 na origem e 40 minutos no destino. O total continua em 2h10. O ajuste deve caber em um ciclo, sem atravessar pausas ou sobrepor outra sessão. Para mover parte de um ciclo anterior de uma sessão retomada que ainda está rodando, pause primeiro para que a correção possa ser sincronizada.

As faturas emitidas permanecem intactas. Se a revisão alcançar um período já faturado para o cliente e moeda de origem ou destino, confira o aviso antes de confirmar. A prévia de uma nova fatura é recalculada se os apontamentos mudarem.

## Coleta e armazenamento

O WorkLog acompanha um aplicativo por vez, mesmo sem cronômetro. Observa a ativação dos aplicativos e verifica o foco aproximadamente a cada 3 segundos. Alternâncias de janela muito curtas podem passar despercebidas. Durante bloqueio, troca de usuário, repouso do Mac ou da tela, a coleta é interrompida. Uma lacuna de mais de 12 segundos entre amostras não é contabilizada.

Após 10 minutos sem interação, a coleta para, salvo quando o processo em primeiro plano está em **Mídia** ou **Entretenimento** e tem saída de áudio ativa. Vídeos silenciosos ou áudio de um processo auxiliar podem ser tratados como inatividade. O limite é configurável.

O histórico registra horários, aplicativo, categoria, classificação, usuário do macOS, computador e, quando disponíveis, domínio autorizado, projeto e grau de confiança. Títulos, caminhos observados e URLs completas são descartados após a identificação. O WorkLog não captura a tela, as teclas, o áudio ou o conteúdo de documentos e mensagens. Os filtros e vínculos que você digita são salvos para uso local.

O banco fica em `~/Library/Application Support/WorkLog/Atividades/`. Um intervalo aberto é salvo aproximadamente a cada 30 segundos e ao terminar. Histórico, regras e vínculos ficam fora do backup JSON e da sincronização do WorkLog. Apontamentos confirmados seguem as mesmas regras de backup e sincronização das demais sessões.

A retenção inicial é de 90 dias, ajustável entre 1 e 365 dias. Em **Privacidade → Apagar histórico de atividades…**, confirme para limpar o histórico deste Mac. Projetos, apontamentos, faturas, regras e vínculos são preservados. Se a coleta continuar ativa, novas atividades voltarão a aparecer.
